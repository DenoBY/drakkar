import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension AppStore {
    /// The origins of the open projects, each once: a server's setup offers their hostings for its git key.
    package func projectOrigins() async -> [String] {
        var origins: [String] = []
        for root in Set(projects.map(\.project.root)) {
            if let origin = try? await services.git.remoteURL(name: "origin", in: root), !origins.contains(origin) {
                origins.append(origin)
            }
        }
        return origins
    }

    /// The origins of the known projects with a place on the machine of `host`, each once, as their folders on this
    /// Mac name them.
    package func placedOrigins(on host: HostID) async -> [String] {
        var origins: [String] = []
        for project in knownProjects where project.places.contains(where: { $0.hostId == host }) {
            if let origin = try? await services.git.remoteURL(name: "origin", in: project.root),
                !origins.contains(origin)
            {
                origins.append(origin)
            }
        }
        return origins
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
