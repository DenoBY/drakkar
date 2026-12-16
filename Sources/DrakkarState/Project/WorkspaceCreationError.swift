import DrakkarModel
import Foundation

/// A workspace that could not be created; the card takes the place of its row.
package struct WorkspaceCreationError: Sendable, Hashable {
    /// The name that was tried.
    package var name: String
    /// One sentence for people: what happened and that nothing was left behind.
    package var explanation: String
    /// Git's own message, shown in mono.
    package var gitMessage: String?
    /// The name to offer instead: `Use ws-5`.
    package var suggestedName: String
    package var agent: AgentKind
    package var request: NewWorkspaceRequest
    /// Worktrees a failed workspace of several repositories made and could not remove again; each stays as an
    /// ordinary workspace of its project ("Delete it…", "Keep it").
    package var leftBehind: [URL] = []
    /// What git refused, which decides what the card offers: the next name, or the same one again.
    package var cause: WorkspaceRefusalCause = .other

    /// What the card calls the workspace: in a folder of several repositories the typed name, which
    /// ``suggestedName`` follows, since the folder is `ws-N` whatever the branch; else the name tried.
    package var shownName: String {
        guard !request.projects.isEmpty, let typed = request.branchName.map({ BranchName.slug(from: $0) }),
            !typed.isEmpty
        else { return name }
        return typed
    }
}

/// What made git refuse a new workspace.
package enum WorkspaceRefusalCause: Sendable, Hashable {
    /// The name or its branch: taken, checked out in another folder, or not a usable name. Only another name
    /// helps (`Use ws-5`).
    case name
    /// Anything else, such as a failing hook or a folder that could not be made: the same name may work once
    /// it is fixed (`Try again`).
    case other
}
