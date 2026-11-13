import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// A project of this Mac with the origins of its repositories.
package struct ProjectOrigins: Sendable {
    package var project: Project
    /// The origin of the project's own folder; `nil` when it is no repository or has none, as a folder of several
    /// repositories often is.
    package var origin: String?
    /// The origins of all its repositories, each once: the folder's own first, then those of the repositories on its
    /// first level by name.
    package var origins: [String]

    package init(project: Project, origin: String?, origins: [String]) {
        self.project = project
        self.origin = origin
        self.origins = origins
    }
}

extension AppStore {
    /// How many `origin` lookups run at once: Welcome may list dozens of projects, each a git process.
    private static let originReads = 8

    /// This Mac's projects with the origins of their repositories.
    ///
    /// The open ones come first, then the rest of Welcome's list, the last opened first. Projects that live only on
    /// servers, have no folder or no repository with an origin are left out.
    ///
    /// A folder of several repositories brings the origins of those on its first level, as its window knows them.
    /// A server's setup offers the hostings of all for its git key, and the projects with an origin of their own as
    /// its first project.
    package func projectsWithOrigins() async -> [ProjectOrigins] {
        var candidates: [Project] = []
        var seen: Set<String> = []
        let open = projects.filter { !$0.isServerPlace }.map { knownProject(at: $0.project.root) ?? $0.project }
        for project in open + knownProjects.lastOpenedFirst where !project.livesOnServers {
            if seen.insert(PathKey.normalized(project.root)).inserted { candidates.append(project) }
        }
        let nested = await nestedRepositories(of: candidates.map(\.root))
        let found = await origins(of: zip(candidates, nested).flatMap { [$0.root] + $1 })
        var next = found.startIndex
        var offered: [ProjectOrigins] = []
        for (project, repositories) in zip(candidates, nested) {
            let own = found[next..<(next + 1 + repositories.count)]
            next += 1 + repositories.count
            var origins: [String] = []
            for origin in own.compactMap(\.self) where !origins.contains(origin) { origins.append(origin) }
            guard !origins.isEmpty else { continue }
            offered.append(ProjectOrigins(project: project, origin: own.first ?? nil, origins: origins))
        }
        return offered
    }

    /// The repositories on the first level of each of `roots`, in their order: an open project's as its window knows
    /// them, the others' as this Mac's host finds them.
    private func nestedRepositories(of roots: [URL]) async -> [[URL]] {
        let files = services.files
        let open = Dictionary(projects.map { (PathKey.normalized($0.project.root), $0.repository) }) { first, _ in
            first
        }
        let folders = roots.map { (root: $0, state: open[PathKey.normalized($0)]) }
        return await eachAtOnce(folders) { root, state in
            switch state {
            case .multiRepo(let folder): folder.projects.filter { !$0.isRoot }.map(\.path)
            case .git, .plainFolder: []
            case .unknown, nil: await files.nestedRepositories(in: root)
            }
        }
    }

    /// The origins of the repositories at `folders`, in their order.
    private func origins(of folders: [URL]) async -> [String?] {
        let git = services.git
        return await eachAtOnce(folders) { folder in try? await git.remoteURL(name: "origin", in: folder) }
    }

    /// `work` of each of `items`, in their order, ``originReads`` at a time.
    private func eachAtOnce<Item: Sendable, Found: Sendable>(
        _ items: [Item],
        _ work: @escaping @Sendable (Item) async -> Found
    ) async -> [Found] {
        var found = [Found?](repeating: nil, count: items.count)
        await withTaskGroup(of: (Int, Found).self) { group in
            var next = 0
            func addWork() {
                guard next < items.count else { return }
                let index = next
                let item = items[index]
                group.addTask { (index, await work(item)) }
                next += 1
            }
            for _ in 0..<Self.originReads { addWork() }
            for await (index, result) in group {
                found[index] = result
                addWork()
            }
        }
        // Every item's work ran: none is left out.
        return found.compactMap(\.self)
    }

    /// The origins of the known projects with a place on the machine of `host`, their repositories' too, each once,
    /// as their folders on this Mac name them.
    package func placedOrigins(on host: HostID) async -> [String] {
        let placed = knownProjects.filter { project in project.places.contains { $0.hostId == host } }
        let nested = await nestedRepositories(of: placed.map(\.root))
        var distinct: [String] = []
        for origin in await origins(of: zip(placed, nested).flatMap { [$0.root] + $1 }).compactMap(\.self)
        where !distinct.contains(origin) {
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
