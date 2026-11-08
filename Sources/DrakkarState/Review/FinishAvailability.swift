import DrakkarModel

/// Why Merge, Push or Create pull request is not offered for a workspace yet.
///
/// One mapping for the workspace context menu and the Review footer, so both say the same.
package enum FinishBlock: Equatable, Sendable {
    /// The branch has no commits of its own against the base.
    case noCommits
    /// The branch has no commits of its own, but the folder holds uncommitted changes.
    case commitFirst
    /// Everything is merged into the branch it merges into already.
    case merged
    /// A merge or rebase stopped halfway in the workspace waits to be finished or aborted.
    case stopped(GitOperation)
    /// A merge or rebase stopped halfway in a project of a workspace of several repositories: `web`.
    case stoppedIn(GitOperation, project: String)

    /// The reason shown in a tooltip and beside the Review footer's Merge; a menu row shows ``note``.
    package var reason: String {
        switch self {
        case .noCommits: "No commits yet"
        case .commitFirst: "Commit first"
        case .merged: "Already merged"
        case .stopped(let operation):
            operation.isMerge
                ? "Finish or abort the merge of \(operation.incoming) first"
                : "Finish or abort the rebase onto \(operation.incoming) first"
        case .stoppedIn(let operation, let project):
            operation.isMerge
                ? "Finish or abort the merge of \(operation.incoming) in \(project) first"
                : "Finish or abort the rebase onto \(operation.incoming) in \(project) first"
        }
    }

    /// The short reason on the right of a menu row: ``reason``, cut down where it would crowd the row.
    package var note: String {
        switch self {
        case .stopped(let operation): operation.isMerge ? "Merge in progress" : "Rebase in progress"
        case .stoppedIn(let operation, let project):
            operation.isMerge ? "Merge in progress in \(project)" : "Rebase in progress in \(project)"
        default: reason
        }
    }

    /// The reason for Merge, `nil` when it is offered.
    ///
    /// - Parameters:
    ///   - commitsAhead: Commits of the branch the base does not have, `nil` while unknown (offered then).
    ///   - hasUncommitted: The workspace holds changes that no commit has.
    ///   - isMerged: The workspace was merged and has nothing new since.
    /// - Returns: The reason, or `nil` when Merge is offered.
    package static func merge(commitsAhead: Int?, hasUncommitted: Bool, isMerged: Bool) -> FinishBlock? {
        if isMerged { return .merged }
        guard let commitsAhead, commitsAhead == 0 else { return nil }
        return hasUncommitted ? .commitFirst : .noCommits
    }

    /// The reason for Push and Create pull request; a merged branch with commits the base lacks (a squash
    /// merge) can still be pushed, one wholly in the base has nothing for a pull request.
    package static func push(commitsAhead: Int?, hasUncommitted: Bool, isMerged: Bool) -> FinishBlock? {
        if isMerged, commitsAhead == 0 { return .merged }
        return merge(commitsAhead: commitsAhead, hasUncommitted: hasUncommitted, isMerged: false)
    }
}

extension WorkspaceModel {
    /// Why Merge is not offered, `nil` when it is: a merge or rebase stopped in the workspace comes first.
    package var mergeBlock: FinishBlock? {
        if let stoppedOperation { return .stopped(stoppedOperation) }
        return FinishBlock.merge(commitsAhead: commitsAhead, hasUncommitted: hasUncommittedChanges, isMerged: isMerged)
    }

    /// Why Push and Create pull request are not offered, `nil` when they are: a merge or rebase stopped in
    /// the workspace comes first, as for Merge.
    package var pushBlock: FinishBlock? {
        if let stoppedOperation { return .stopped(stoppedOperation) }
        return FinishBlock.push(commitsAhead: commitsAhead, hasUncommitted: hasUncommittedChanges, isMerged: isMerged)
    }

    /// True when the folder or the line counts show changes that no commit holds, new files included;
    /// it only matters while ``commitsAhead`` is 0.
    package var hasUncommittedChanges: Bool {
        (uncommittedCount ?? 0) > 0 || changedFiles > 0 || additions > 0 || deletions > 0
    }
}
