import DrakkarModel
import DrakkarServices
import Foundation

/// A session the row menu offers to continue: `↻ Add login form validation   2h · 14 msg`.
package struct RowMenuSession: Sendable, Hashable, Identifiable {
    package var summary: SessionSummary
    /// When it last ran and how many messages it has: `2h · 14 msg`.
    package var note: String

    package var id: String { summary.id }
    package var title: String { summary.title }
}

/// What a click on a sidebar row without tabs offers: sessions of its folder to continue, and new
/// tabs.
package struct RowMenu: Sendable, Hashable {
    /// The folder of the row.
    package var workspacePath: URL
    /// Sessions of the folder that run nowhere, newest first; empty shows only the New items.
    package var sessions: [RowMenuSession]
    /// Sessions the Sessions mode lists with ``sessionsFilter``: the N of All N sessions….
    package var total: Int
    /// The Branch filter All N sessions… sets: the row's branch, or every session without one.
    package var sessionsFilter: SessionBranchFilter
}

extension ProjectStore {
    /// The row menu lists at most this many sessions.
    static let rowMenuSessionLimit = 5

    /// A single click on the row of `workspace` in the sidebar, of whichever place is shown.
    ///
    /// A row with tabs shows its last one, and this place with it. A row without them starts nothing by
    /// itself and leaves the shown place as it is: the menu it gets lets the user continue a session or
    /// open a new tab, and only that shows this place.
    ///
    /// - Returns: The menu to show under the row; `nil` when a tab came forward, or when one
    ///   appeared or the workspace went away while the sessions were read.
    package func clickRow(_ workspace: WorkspaceModel, now: Date = Date()) async -> RowMenu? {
        if let tab = lastTab(of: workspace) {
            tabStore.showPlace(self)
            activate(tab)
            return nil
        }
        let store = services.sessions
        async let summaries = store.sessions(in: sessionScope)
        async let live = store.liveSessions()
        let (all, running) = await (summaries, live)
        guard lastTab(of: workspace) == nil, workspace.isMain || self.workspace(at: workspace.path) === workspace
        else { return nil }
        return rowMenu(for: workspace, sessions: all, live: running, now: now)
    }

    /// The menu of a row without tabs, from the sessions of the project's folders.
    ///
    /// - Parameters:
    ///   - workspace: The row's copy.
    ///   - sessions: Every session of ``sessionScope``.
    ///   - live: Running agent processes; their sessions cannot be continued here.
    ///   - now: The current time, for the notes.
    ///   - calendar: Calendar of the notes' dates.
    /// - Returns: The menu: CONTINUE, its count for All N sessions… and the filter it sets.
    func rowMenu(
        for workspace: WorkspaceModel,
        sessions: [SessionSummary],
        live: [AgentPresence],
        now: Date,
        calendar: Calendar = .current
    ) -> RowMenu {
        var places = SessionPlaces(project: self)
        let busy = Set(tabs.flatMap(\.orderedPanes).compactMap(\.sessionID)).union(live.map(\.sessionID))
        let interactive = sessions.filter { !$0.isHeadless }
        let own =
            interactive
            .filter { !busy.contains($0.id) && Self.place(places.place(of: $0.cwd), is: workspace) }
            .sorted { $0.updatedAt > $1.updatedAt }
        var picked = Array(own.prefix(Self.rowMenuSessionLimit))
        // The session the workspace's last tab ran is the one a click used to continue; it stays
        // within reach however many came after it.
        if let last = workspace.lastSessionID, !picked.contains(where: { $0.id == last }),
            let session = own.first(where: { $0.id == last })
        {
            picked[picked.count - 1] = session
        }
        let filter: SessionBranchFilter = workspace.branch.map { .branch($0) } ?? .all
        let total = interactive.count { session in
            switch filter {
            case .branch(let name): session.branch == name
            case .all, .workspaces: true
            }
        }
        return RowMenu(
            workspacePath: workspace.path,
            sessions: picked.map { session in
                let ago = SessionDates.short(session.updatedAt, now: now, calendar: calendar)
                return RowMenuSession(summary: session, note: "\(ago) · \(session.messageCount) msg")
            },
            total: total,
            sessionsFilter: filter
        )
    }

    /// Continues a session of the row menu in a new tab of its agent in its folder, this place shown.
    package func continueSession(_ session: RowMenuSession) async {
        tabStore.showPlace(self)
        await reopen(session.summary, as: .continuing)
    }

    /// Opens a new shell or agent in the folder of `workspace` (the row menu's New … tab), this place shown.
    ///
    /// A tab that appeared meanwhile gets the pane as a split, since a workspace has one tab.
    package func openNewTab(_ kind: AgentKind, in workspace: WorkspaceModel) {
        let start: AgentStart? = kind.isAgent ? .new(sessionID: UUID()) : nil
        if !workspace.isMain, let tab = tab(for: workspace) {
            tabStore.showPlace(self)
            let pane = PaneModel(kind: kind, directory: workspace.path)
            tab.add(pane, beside: tab.focusedPane?.id, axis: .sideBySide)
            launch(pane, start: start)
            activate(tab)
            return
        }
        guard workspace.isMain || self.workspace(at: workspace.path) === workspace else { return }
        tabStore.showPlace(self)
        addTab(in: workspace.path, kind: kind, start: start)
    }

    /// Shows the Sessions mode with the row's sessions (All N sessions…) in the place shown now: its list holds every
    /// place's sessions, so the row of another place shows nothing of its own for it.
    package func showSessions(of menu: RowMenu) {
        let shown = tabStore.shownStore
        shown.sessionsBranchRequest = menu.sessionsFilter
        shown.show(.sessions)
    }

    /// The tab a click on the row brings forward: the one shown last, or for the main checkout its
    /// last tab.
    private func lastTab(of workspace: WorkspaceModel) -> TabModel? {
        guard workspace.isMain else { return tab(for: workspace) }
        return lastTabIDs[main.path].flatMap(tab(id:)) ?? mainTabs.last
    }

    /// True when a session that ran at `place` belongs to the row of `workspace`.
    private static func place(_ place: SessionPlace, is workspace: WorkspaceModel) -> Bool {
        switch place {
        case .main: workspace.isMain
        case .workspace(_, let path): !workspace.isMain && path == workspace.path
        case .removedWorkspace, .elsewhere: false
        }
    }
}
