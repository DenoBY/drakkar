import DrakkarModel

/// "Set up workspaces for …?", asked before the first workspace of a project never set up is made.
package struct WorkspaceSetupQuestion: Sendable, Hashable {
    /// The New workspace that asked; Nothing to set up makes it, and so does Done after Set up….
    package var request: NewWorkspaceRequest
    /// The usual heavy untracked folders and files a new workspace would not get, for "Not copied yet".
    package var notCopied: [NotCopiedEntry]

    package init(request: NewWorkspaceRequest, notCopied: [NotCopiedEntry]) {
        self.request = request
        self.notCopied = notCopied
    }
}

/// The user's answer to "Set up workspaces for …?".
package enum WorkspaceSetupAnswer: Sendable, Hashable {
    /// Nothing to set up: the project counts as set up, and the workspace is made.
    case nothing
    /// Set up…: Workspace settings open; the workspace is made after their Done.
    case setUp
    /// Ask the agent: an agent sets the project up; no workspace is made.
    case askAgent
}
