import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension AppStore {
    /// How many `origin` lookups run at once: Welcome may list dozens of projects, each a git process.
    private static let originReads = 8

    /// This Mac's projects with an `origin`, each with it: the open ones first, then the rest of Welcome's list, the
    /// last opened first. Projects that live only on servers, have no folder or no origin are left out.
    ///
    /// A server's setup offers their hostings for its git key, and them as its first project.
    package func projectsWithOrigin() async -> [(project: Project, origin: String)] {
        var candidates: [Project] = []
        var seen: Set<String> = []
        let open = projects.filter { !$0.isServerPlace }.map { knownProject(at: $0.project.root) ?? $0.project }
        for project in open + knownProjects.lastOpenedFirst where !project.livesOnServers {
            if seen.insert(PathKey.normalized(project.root)).inserted { candidates.append(project) }
        }
        let origins = await origins(of: candidates.map(\.root))
        return zip(candidates, origins).compactMap { project, origin in origin.map { (project, $0) } }
    }

    /// The origins of the projects at `roots`, in their order, ``originReads`` lookups at a time.
    private func origins(of roots: [URL]) async -> [String?] {
        let git = services.git
        var found = [String?](repeating: nil, count: roots.count)
        await withTaskGroup(of: (Int, String?).self) { group in
            var next = 0
            func addRead() {
                guard next < roots.count else { return }
                let index = next
                let root = roots[index]
                group.addTask { (index, try? await git.remoteURL(name: "origin", in: root)) }
                next += 1
            }
            for _ in 0..<Self.originReads { addRead() }
            for await (index, origin) in group {
                found[index] = origin
                addRead()
            }
        }
        return found
    }

    /// The origins of the known projects with a place on the machine of `host`, each once, as their folders on this
    /// Mac name them.
    package func placedOrigins(on host: HostID) async -> [String] {
        let placed = knownProjects.filter { project in project.places.contains { $0.hostId == host } }
        var distinct: [String] = []
        for origin in await origins(of: placed.map(\.root)).compactMap(\.self) where !distinct.contains(origin) {
            distinct.append(origin)
        }
        return distinct
    }

    /// Posts the one macOS notification of what the servers did while this Mac was away, as the other notifications
    /// go: only while Drakkar is in the background, and only when Settings › Notifications shows the category's.
    ///
    /// - Parameters:
    ///   - title: Its first line.
    ///   - body: How many events, and how many agents wait for an answer.
    ///   - waiting: Whether an agent waits for an answer: it then counts as one that needs the user.
    package func notifyAway(title: String, body: String, waiting: Bool) {
        let category: NoticeCategory = waiting ? .needsYou : .finished
        let shown = settings.notifications[category]
        guard !isActive, shown.macOS else { return }
        let banner = BannerNotification(category: category, title: title, body: body, sound: shown.sound)
        Task { [services] in await services.notifier.post(banner) }
    }

    /// Tells in the bell that the machine a workspace moved from kept its copy, as the cleanup of the machines'
    /// journals found it: what changed there after the move is only there.
    ///
    /// Each move is told once: this Mac's cache keeps the moves told of across launches, read first when it was not
    /// yet.
    func noteStayed(_ move: StayedMove) {
        let id = services.thisMacId
        guard machines.caches[id] == nil, let cache = services.machineCache else {
            tellStayed(move)
            return
        }
        Task { [weak self] in
            let kept = await cache.load(id)
            // Re-check after await: what was kept meanwhile is newer than the file.
            guard let self else { return }
            if let kept { machines.caches[id] = machines.caches[id].map { kept.overlaid(with: $0) } ?? kept }
            tellStayed(move)
        }
    }

    private func tellStayed(_ move: StayedMove) {
        let id = services.thisMacId
        var cache = machines.caches[id] ?? MachineCache()
        guard cache.toldStayedMoves?.contains(move.id) != true else { return }
        cache.toldStayedMoves = (cache.toldStayedMoves ?? []) + [move.id]
        machines.caches[id] = cache
        keepCacheSoon(of: id)
        noticeCenter.post(
            .message(NoticeMessage(.waiting, title: move.title, detail: move.reason)),
            category: nil,
            in: appNoticeWindow
        )
    }

    /// Forgets the moves told of that the machines' journals keep no more, as a cleanup that listed every machine
    /// found: they ended.
    func forgetEndedStayed(keeping listed: Set<UUID>) {
        let id = services.thisMacId
        guard var cache = machines.caches[id], let told = cache.toldStayedMoves else { return }
        let left = told.filter(listed.contains)
        guard left != told else { return }
        cache.toldStayedMoves = left.isEmpty ? nil : left
        machines.caches[id] = cache
        keepCacheSoon(of: id)
    }

    /// This Mac's Claude Code as a move of a workspace to or from this Mac reaches it: the claude of Settings, else the
    /// one the lookup finds; `nil` when the window has none to give.
    package var thisMacMoveClaude: (any MoveClaude)? {
        services.thisMacClaude?(settings.agentPaths[.claude])
    }
}
