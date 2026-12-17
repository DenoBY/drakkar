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
    /// A tab was opened in it since an agent asked to remove it at the end of its turn.
    case tabOpenedSinceAsked
    /// A program runs in a tab of it other than the asking agent's: the names it was found by, maybe none.
    case programRunning([String])
    /// The branch it merges into is another than the one a merge or removal read.
    case targetChanged
    /// Its synced agent files conflict with the target's, at these paths: SYNCED FILES in its Review settles them.
    case syncedFileConflict([String])
    /// A removal would lose work the Delete dialog asks the user about.
    case needsConfirmation
    /// Its agent works, and a rebase would rewrite the branch under it.
    case agentWorkingBeforeRebase
    /// It has uncommitted files, at these paths, that a removal would lose.
    case uncommittedFiles([String])
    /// The window no longer lists it.
    case goneFromList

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
        case .tabOpenedSinceAsked: "\(name) has a tab opened since the agent asked."
        case .programRunning(let names):
            "\(name) has a program running" + (names.isEmpty ? "." : ": " + names.joined(separator: ", ") + ".")
        case .targetChanged: "\(name)'s merge target changed meanwhile."
        case .syncedFileConflict(let paths):
            "\(name) has a synced file conflict: \(paths.joined(separator: ", ")). Settle it in Review."
        case .needsConfirmation: "\(name) holds work Delete would ask about. Delete it from Review."
        case .agentWorkingBeforeRebase:
            "\(name)'s agent is working — a rebase rewrites the branch under it. Try again when it stops."
        case .uncommittedFiles(let paths): "\(name) has uncommitted files: \(paths.joined(separator: ", "))."
        case .goneFromList: "\(name) is no longer listed."
        }
    }
}
