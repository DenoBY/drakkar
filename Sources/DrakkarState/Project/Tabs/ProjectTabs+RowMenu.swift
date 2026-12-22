import DrakkarModel
import DrakkarServices
import Foundation

/// What a single click on a sidebar row did.
package enum RowClick: Sendable, Equatable {
    /// The row's last tab came forward, its place shown.
    case showedTab
    /// The row has no tabs: the sidebar shows its menu of new tabs under it, over the place shown.
    case opensMenu
}

extension ProjectTabs {
    /// A single click on the row of `workspace` in the sidebar, of whichever place is shown.
    ///
    /// A row with tabs shows its last one, and this place with it. A row without them starts nothing by
    /// itself and leaves the shown place as it is: the menu it gets lets the user open a new tab, and only
    /// that shows this place.
    package func clickRow(_ workspace: WorkspaceModel) -> RowClick {
        guard let tab = lastTab(of: workspace) else { return .opensMenu }
        delegate?.showThisPlace()
        activate(tab)
        return .showedTab
    }

    /// Opens a new shell or agent in the folder of `workspace` (the row menu's New … tab), this place shown.
    package func openNewTab(_ kind: AgentKind, in workspace: WorkspaceModel) {
        openTab(kind, start: kind.isAgent ? .new(sessionID: UUID()) : nil, in: workspace)
    }

    /// The past session the row menu of `workspace` offers to resume: the one its last tab ran, else the newest
    /// one of its folder that runs nowhere; `nil` for the main checkout, whose menu offers none.
    package func sessionToResume(in workspace: WorkspaceModel) async -> String? {
        guard !workspace.isMain else { return nil }
        if let session = workspace.lastSessionID { return session }
        guard case .resume(let session) = await programs.latestSession(in: workspace.path) else { return nil }
        return session
    }

    /// The agent the row menu's Resume item of `workspace` names and starts.
    package func agentToResume(in workspace: WorkspaceModel) -> AgentKind {
        // swiftlint:disable:next default_agent_fallback - no agent ran in it yet
        workspace.lastAgent.flatMap { $0.isAgent ? $0 : nil } ?? .defaultAgent
    }

    /// Opens the agent of `workspace` on its past session `sessionID` (the row menu's Resume item), this place shown.
    package func resume(_ sessionID: String, in workspace: WorkspaceModel) {
        openTab(agentToResume(in: workspace), start: .resume(sessionID: sessionID), in: workspace)
    }

    /// Opens `kind` on `start` in the folder of `workspace`, this place shown.
    ///
    /// A tab that appeared meanwhile gets the pane as a split, since a workspace has one tab.
    private func openTab(_ kind: AgentKind, start: AgentStart?, in workspace: WorkspaceModel) {
        if !workspace.isMain, let tab = tab(for: workspace) {
            delegate?.showThisPlace()
            let pane = PaneModel(kind: kind, directory: workspace.path)
            tab.add(pane, beside: tab.focusedPane?.id, axis: .sideBySide)
            programs.launch(pane, start: start)
            activate(tab)
            return
        }
        guard workspace.isMain || delegate?.workspace(at: workspace.path) === workspace else { return }
        delegate?.showThisPlace()
        addTab(in: workspace.path, kind: kind, start: start)
    }

    /// The tab a click on the row brings forward: the one shown last, or for the main checkout its
    /// last tab.
    private func lastTab(of workspace: WorkspaceModel) -> TabModel? {
        guard workspace.isMain else { return tab(for: workspace) }
        return lastTabID(of: model.main.path).flatMap(model.tab(id:)) ?? model.mainTabs.last
    }
}

/// The single clicks on the rows of a sidebar: a row without tabs gets its menu once the session it offers to resume
/// is read, and only the last click's menu opens.
@MainActor
package final class RowClicks {
    private var reading: Task<Void, Never>?

    package init() {}

    /// A single click on the row of `workspace` of `project`; a menu an earlier click still reads for is dropped.
    ///
    /// `openMenu` opens the row's menu with the session it offers to resume. Returns the reading of the session for
    /// the row's menu; `nil` when the click opens none.
    @discardableResult
    package func click(
        _ workspace: WorkspaceModel,
        of project: ProjectStore,
        openMenu: @escaping (String?) -> Void
    ) -> Task<Void, Never>? {
        cancel()
        guard project.tabState.clickRow(workspace) == .opensMenu else { return nil }
        let reading = Task { [weak project] in
            guard let project else { return }
            let session = await project.tabState.sessionToResume(in: workspace)
            // Re-check after await: a later click owns the menu.
            guard !Task.isCancelled else { return }
            openMenu(session)
        }
        self.reading = reading
        return reading
    }

    /// Drops the menu a click still reads for, as when the row's click does something else.
    package func cancel() {
        reading?.cancel()
        reading = nil
    }
}
