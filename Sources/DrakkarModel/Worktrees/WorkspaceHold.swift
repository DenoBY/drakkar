/// What keeps a workspace from being merged or removed right now: the window's checks and the host engine's name it
/// with the same sentence, in notices and in the agent's answers alike.
package enum WorkspaceHold: Sendable, Hashable {
    /// Review runs another merge, push or delete.
    case reviewBusy
    /// A merge or removal of the workspace runs.
    case beingFinished
    /// A project is being added to the workspace of several repositories.
    case addingProject
    /// The workspace still copies files or runs its first setup.
    case beingCreated
    /// A removal of the workspace, or of one it is inside, runs.
    case beingDeleted
    /// A setup, full setup or teardown runs in it.
    case setupRunning
    /// An agent in its tabs works or waits.
    case agentWorking
    /// Its tabs hold more than agents that neither work nor wait: a shell may run anything.
    case notOnlyIdleAgents
    /// Files open in the editor there have edits not on disk.
    case unsavedFiles(Int)
    /// Review notes on it are not sent.
    case unsentNotes(Int)
    /// A Review dialog about it is open: `Merge`, `Conflicts` or `Delete`.
    case openDialog(String)

    /// The refusal as the user and the agent read it.
    package var sentence: String {
        switch self {
        case .reviewBusy: "Review is running another merge, push or delete. Try again when it is done."
        case .beingFinished: "It is being merged or removed right now. Try again when that is done."
        case .addingProject: "A project is being added to it. Try again once that is done."
        case .beingCreated: "It is still being created."
        case .beingDeleted: "It is being deleted already."
        case .setupRunning: "A setup or teardown is running in it. Try again once it ends."
        case .agentWorking: "An agent in it is working."
        case .notOnlyIdleAgents: "Something other than an idle agent is open in it."
        case .unsavedFiles(let count): "It has " + plural(count, "unsaved file", "unsaved files") + "."
        case .unsentNotes(let count): "It has " + plural(count, "unsent review note", "unsent review notes") + "."
        case .openDialog(let dialog): "It is open in Review's \(dialog) dialog."
        }
    }
}
