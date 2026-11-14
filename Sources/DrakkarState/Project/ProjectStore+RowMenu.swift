import DrakkarModel
import DrakkarServices
import Foundation

/// What a click on a sidebar row without tabs offers: All N sessions… of its branch, and new tabs.
package struct RowMenu: Sendable, Hashable {
    /// The folder of the row.
    package var workspacePath: URL
    /// Sessions the Sessions mode lists with ``sessionsFilter``: the N of All N sessions…; none shows only the New
    /// items.
    package var total: Int
    /// The Branch filter All N sessions… sets: the row's branch, or every session without one.
    package var sessionsFilter: SessionBranchFilter
}

extension ProjectStore {
    /// A single click on the row of `workspace` in the sidebar, of whichever place is shown.
    ///
    /// A row with tabs shows its last one, and this place with it. A row without them starts nothing by
    /// itself and leaves the shown place as it is: the menu it gets lets the user open a new tab or the
    /// row's sessions, and only a new tab shows this place.
    ///
    /// - Returns: The menu to show under the row; `nil` when a tab came forward, or when one
    ///   appeared or the workspace went away while the sessions were read.
    package func clickRow(_ workspace: WorkspaceModel) async -> RowMenu? {
        if let tab = lastTab(of: workspace) {
            tabStore.showPlace(self)
            activate(tab)
            return nil
        }
        let sessions = await services.sessions.sessions(in: sessionScope)
        guard lastTab(of: workspace) == nil, workspace.isMain || self.workspace(at: workspace.path) === workspace
        else { return nil }
        return rowMenu(for: workspace, sessions: sessions)
    }

    /// The menu of a row without tabs, from the sessions of the project's folders.
    ///
    /// - Parameters:
    ///   - workspace: The row's copy.
    ///   - sessions: Every session of ``sessionScope``.
    /// - Returns: The menu: the count for All N sessions… and the filter it sets.
    func rowMenu(for workspace: WorkspaceModel, sessions: [SessionSummary]) -> RowMenu {
        let filter: SessionBranchFilter = workspace.branch.map { .branch($0) } ?? .all
        let total = sessions.count { session in
            guard !session.isHeadless else { return false }
            return switch filter {
            case .branch(let name): session.branch == name
            case .all, .workspaces: true
            }
        }
        return RowMenu(workspacePath: workspace.path, total: total, sessionsFilter: filter)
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
}
