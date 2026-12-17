import DrakkarModel

/// A dialog the project window shows.
package enum ProjectDialog: Sendable, Hashable {
    case close(CloseRequest)
    /// "Close the pane?": a program runs in it, and closing stops it.
    case closePane(PaneCloseRequest)
    /// "Close the tab?": programs run in its shells, and closing stops them.
    case closeTabs(TabCloseRequest)
    /// New workspace in a repository without commits: commit first.
    case firstCommit(agent: AgentKind, request: NewWorkspaceRequest)
    /// "Set up workspaces for …?": the first New workspace of a project never set up.
    case setUpWorkspaces(WorkspaceSetupQuestion)
}
