#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension GitError: UserFacingError {
    package var sentence: String {
        switch self {
        case .commandFailed(let command, let status, let message, _):
            message.isEmpty ? "git \(command) failed with exit status \(status)." : message
        case .timedOut(let command): "git \(command) took too long and was stopped."
        case .detachedHead: "HEAD is detached: check out a branch first."
        case .pushRejected(.remote(let reason, let explanation)):
            // The remote's own words say why; git's summary only names the hook that declined.
            "The remote refused the push: \(explanation.isEmpty ? reason : explanation.joined(separator: " "))"
        case .pushRejected(.needsUpdate):
            "The remote has commits this branch doesn’t have; nothing was pushed. Bring them in first, then push "
                + "again."
        case .pushRejected(.staleLease):
            "The remote branch has commits this branch never took in; nothing was pushed. Bring them in first, then "
                + "push again."
        case .gitNotFound: "git is not installed"
        case .noCommits: "The repository has no commits yet"
        case .stagedChanges: "Changes were staged there meanwhile; nothing merged. Commit or unstage them first."
        case .notFastForward: "The branch has commits of its own now; nothing changed. Merge or rebase it."
        case .headMoved(let folder): "\(folder.lastPathComponent) got new commits since it was checked; it stays."
        case .mergeInProgress, .rebaseInProgress, .cherryPickInProgress, .updateConflicted, .operationChanged,
            .unresolvedConflicts,
            .changedOnDisk, .checkedOutElsewhere, .rebaseNeedsCheckout, .holdsRepository, .trashFailed:
            operationSentence
        }
    }

    /// The sentence of an error about a merge or rebase, stopped or undone.
    private var operationSentence: String {
        switch self {
        case .mergeInProgress:
            "A merge is in progress: commit all of its files together, or undo it with git merge --abort."
        case .rebaseInProgress:
            "A rebase is in progress: finish it with git rebase --continue or undo it with git rebase --abort."
        case .updateConflicted(let paths):
            "The update conflicts in \(Self.listed(paths)); it was undone and nothing changed."
        case .cherryPickInProgress:
            "A cherry-pick is in progress: finish it with git cherry-pick --continue or undo it with "
                + "git cherry-pick --abort."
        case .operationChanged(let noun):
            "The \(noun) changed since you looked; open it again."
        case .unresolvedConflicts(let paths):
            "Conflict markers are still in \(Self.listed(paths)): resolve them before committing, or mark "
                + "\(paths.count == 1 ? "it" : "them") resolved with git add in a terminal."
        case .changedOnDisk(let path):
            "\(path) changed on disk since Merge… opened, so nothing was written. Open Merge… again."
        case .checkedOutElsewhere(let branch, let folder): "\(branch) is checked out in \(folder.lastPathComponent)"
        case .rebaseNeedsCheckout(let branch): MergeTarget.rebaseRefusal(into: branch)
        case .holdsRepository(let folder): "\(folder)/ holds a git repository: move it out first."
        case .trashFailed(let path, let message): "\(path) could not be moved to the Trash: \(message)"
        default: sentence
        }
    }

    /// The first three paths, and how many more there are.
    private static func listed(_ paths: [String]) -> String {
        let shown = paths.prefix(3).joined(separator: ", ")
        return paths.count > 3 ? "\(shown) and \(paths.count - 3) more" : shown
    }
}
