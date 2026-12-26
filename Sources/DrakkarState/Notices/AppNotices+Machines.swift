import DrakkarCore
import DrakkarModel
import Foundation

/// What the window tells of a server whose host started anew.
@MainActor
package protocol MachineRestartDelegate: AnyObject {
    /// Tells that the host of the server `host` started anew under the sessions of `panes`, which ended with it, the
    /// first one's at `at`.
    func sessionsEnded(withMachine host: HostID, panes: [(store: ProjectStore, tab: TabModel)], at: Date)
}

/// The news of machines in the window: a workspace moved, a host that started anew under open sessions, Claude's
/// sign-in, a concern of a machine, what the servers did while this Mac was away.
extension AppNotices {
    /// Posts news of a machine in the window in front, in the server category; Show goes to `tab` of `store`, when
    /// given.
    ///
    /// - Parameters:
    ///   - notice: The news.
    ///   - tab: The tab Show opens.
    ///   - store: The store whose tabs hold `tab`: a project's, or its place's on a server.
    /// - Returns: The notice's id.
    @discardableResult
    package func post(_ notice: MachineNotice, showing tab: TabModel? = nil, of store: ProjectStore? = nil) -> UUID {
        var source = NoticeSource.app
        if let tab, let store {
            source = NoticeSource(
                project: store.tabStore.project.root,
                projectName: store.project.name,
                tab: tab.id,
                tabTitle: store.tabNoticeTitle(of: tab)
            )
        }
        return noticeCenter.post(.machine(notice), category: .server, from: source, in: appNoticeWindow)
    }

    /// Tells what the servers did while this Mac was away, as one notice of the summary's category: Settings ›
    /// Notifications of it say whether it shows in the window in front or as a macOS banner in the background, and the
    /// sound either plays; the history keeps it behind the bell's own row of it.
    ///
    /// - Returns: The notice's id.
    @discardableResult
    package func tellAway(_ summary: AwaySummary) -> UUID {
        noticeCenter.post(.machine(.away(summary)), category: summary.category, in: appNoticeWindow)
    }

    /// Takes back the notice `id` of a machine whose news is over, such as a concern that went.
    package func withdrawMachineNotice(_ id: UUID) {
        noticeCenter.withdraw(id)
    }

    /// How long the panes of a server whose sessions ended with it gather before one notice tells them all: their
    /// attaches are refused one by one as the server answers again.
    static let endedSessionsGathering: Duration = .seconds(2)

    /// Notes that the session of the agent of `pane` of `store` ended with its server at `date`, as after it
    /// restarted: the panes of a server that end together make one notice.
    package func sessionEndedWithMachine(_ pane: PaneModel, of store: ProjectStore, at date: Date) {
        let host = store.place.hostId
        var gathered = endedSessions[host] ?? EndedSessions(at: date)
        gathered.panes.append((store, pane.id))
        guard gathered.telling == nil else {
            endedSessions[host] = gathered
            return
        }
        gathered.telling = Task { [weak self] in
            try? await Task.sleep(for: Self.endedSessionsGathering)
            self?.tellEndedSessions(of: host)
        }
        endedSessions[host] = gathered
    }

    private func tellEndedSessions(of host: HostID) {
        guard let gathered = endedSessions.removeValue(forKey: host) else { return }
        // Re-check after the wait: a pane closed meanwhile is not told.
        let panes = gathered.panes.compactMap { ended -> (store: ProjectStore, tab: TabModel)? in
            let store = ended.store
            guard !store.isClosed,
                let tab = store.tabs.first(where: { $0.panes[ended.pane] != nil })
            else { return nil }
            return (store, tab)
        }
        guard !panes.isEmpty else { return }
        machineRestarts?.sessionsEnded(withMachine: host, panes: panes, at: gathered.at)
    }

    /// The tabs of the panes open in a window whose agent runs on the server `host`: their stores and the tabs.
    package func agentTabs(on host: HostID) -> [(store: ProjectStore, tab: TabModel)] {
        placeStores.filter { $0.place.hostId == host && !$0.isClosed }.flatMap { store in
            store.tabs.filter { tab in tab.orderedPanes.contains { $0.kind.isAgent } }.map { (store, $0) }
        }
    }
}

/// The panes of a server whose sessions ended with it, gathered for one notice.
struct EndedSessions {
    /// When the first of them lost its connection.
    var at: Date
    /// The panes, by their store and id.
    var panes: [(store: ProjectStore, pane: UUID)] = []
    // swiftlint:disable:previous whole_store_carried - carries each pane's store to the one notice
    /// The wait before the notice.
    var telling: Task<Void, Never>?

    init(at: Date) {
        self.at = at
    }
}
