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

    /// Returns the refusal about the workspace `name` as the user and the agent read it.
    package func sentence(of name: String) -> String {  // swiftlint:disable:this cyclomatic_complexity
        switch self {
        case .reviewBusy: "Review is running another merge, push or delete. Try again when it is done."
        case .beingFinished: "\(name) is being merged or removed right now. Try again when that is done."
        case .addingProject: "\(name) is getting a project added. Try again once that is done."
        case .beingCreated: "\(name) is still being created."
        case .beingDeleted: "\(name) is being deleted already."
        case .setupRunning: "\(name)'s setup or teardown is running. Try again once it ends."
        case .agentWorking: "\(name)'s agent is still working."
        case .notOnlyIdleAgents: "\(name) has something other than an idle agent open."
        case .unsavedFiles(let count): "\(name) has " + plural(count, "unsaved file") + "."
        case .unsentNotes(let count): "\(name) has " + plural(count, "unsent review note") + "."
        case .openDialog(let dialog): "\(name) is open in Review's \(dialog) dialog."
        }
    }
}
