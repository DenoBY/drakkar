/// What keeps a workspace from being merged or removed right now: the window's checks and the host engine's word it
/// alike, naming the workspace to the agent and not under a notice whose title names it already.
package enum WorkspaceHold: Sendable, Hashable, Codable {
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
    /// Its agent's turn is over, and it still runs these background tasks.
    case agentRunsBackground(BackgroundTaskCounts)
    /// Its agent's turn is over, and it waits for this many workspaces it created.
    case agentWaitsForWorkspaces(Int)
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
    /// It left the window's list meanwhile.
    case gone
    /// It is the asking agent's own: removing it now would end the call, so it goes once that agent's turn ends.
    case askersOwn

    /// Returns the refusal about the workspace `name` as the agent reads it.
    package func sentence(of name: String) -> String {
        sentence(subject: name, possessive: name + "'s")
    }

    /// The refusal under a notice whose title names the workspace already, such as "It is still being created.".
    package var notice: String {
        sentence(subject: "It", possessive: "Its")
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func sentence(subject: String, possessive: String) -> String {
        switch self {
        case .reviewBusy: "Review is running another merge, push or delete. Try again when it is done."
        case .beingFinished: "\(subject) is being merged or removed right now. Try again when that is done."
        case .addingProject: "\(subject) is getting a project added. Try again once that is done."
        case .beingCreated: "\(subject) is still being created."
        case .beingDeleted: "\(subject) is being deleted already."
        case .setupRunning: "\(possessive) setup or teardown is running. Try again once it ends."
        case .agentWorking: "\(possessive) agent is still working."
        case .agentRunsBackground(let tasks): "\(possessive) agent still runs \(Self.backgroundPhrase(tasks))."
        case .agentWaitsForWorkspaces(let count): "\(possessive) agent is waiting for \(plural(count, "workspace"))."
        case .notOnlyIdleAgents: "\(subject) has something other than an idle agent open."
        case .unsavedFiles(let count): "\(subject) has " + plural(count, "unsaved file") + "."
        case .unsentNotes(let count): "\(subject) has " + plural(count, "unsent review note") + "."
        case .openDialog(let dialog): "\(subject) is open in Review's \(dialog) dialog."
        case .tabOpenedSinceAsked: "\(subject) has a tab opened since the agent asked."
        case .programRunning(let names):
            "\(subject) has a program running" + (names.isEmpty ? "." : ": " + names.joined(separator: ", ") + ".")
        case .targetChanged: "\(possessive) merge target changed meanwhile."
        case .syncedFileConflict(let paths):
            "\(subject) has a synced file conflict: \(paths.joined(separator: ", ")). Settle it in Review."
        case .needsConfirmation: "\(subject) holds work Delete would ask about. Delete it from Review."
        case .agentWorkingBeforeRebase:
            "\(possessive) agent is working — a rebase rewrites the branch under it. Try again when it stops."
        case .uncommittedFiles(let paths): "\(subject) has uncommitted files: \(paths.joined(separator: ", "))."
        case .gone: "\(subject) is gone."
        case .askersOwn: "\(subject) is the asking agent's own workspace: it goes once the agent's turn ends."
        }
    }
}
