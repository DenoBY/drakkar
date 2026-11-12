import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices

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

    /// Tells in the bell that the machine a workspace moved from kept its copy, as the cleanup of the machines' journals
    /// found it: what changed there after the move is only there.
    func noteStayed(_ move: StayedMove) {
        noticeCenter.post(
            .message(NoticeMessage(.waiting, title: move.title, detail: move.reason)),
            category: nil,
            in: appNoticeWindow
        )
    }

    /// This Mac's Claude Code as a move of a workspace to or from this Mac reaches it: the claude of Settings, else the
    /// one the lookup finds; `nil` when the window has none to give.
    package var thisMacMoveClaude: (any MoveClaude)? {
        services.thisMacClaude?(settings.agentPaths[.claude])
    }
}
