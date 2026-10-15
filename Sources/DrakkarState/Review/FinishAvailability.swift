/// Why Merge, Push or Create pull request is not offered for a workspace yet.
///
/// One mapping for the workspace context menu and the Review footer, so both say the same.
package enum FinishBlock: Equatable, Sendable {
    /// The branch has no commits of its own against the base.
    case noCommits
    /// The branch has no commits of its own, but the folder holds uncommitted changes.
    case commitFirst
    /// Everything is merged into the main branch already.
    case merged

    /// The short reason shown in a menu row and a tooltip.
    package var reason: String {
        switch self {
        case .noCommits: "No commits yet"
        case .commitFirst: "Commit first"
        case .merged: "Already merged"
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

    /// The reason for Push and Create pull request; a merged branch can still be pushed.
    package static func push(commitsAhead: Int?, hasUncommitted: Bool) -> FinishBlock? {
        merge(commitsAhead: commitsAhead, hasUncommitted: hasUncommitted, isMerged: false)
    }
}

extension WorkspaceModel {
    /// Why Merge is not offered, `nil` when it is.
    package var mergeBlock: FinishBlock? {
        FinishBlock.merge(commitsAhead: commitsAhead, hasUncommitted: hasUncommittedChanges, isMerged: isMerged)
    }

    /// Why Push and Create pull request are not offered, `nil` when they are.
    package var pushBlock: FinishBlock? {
        FinishBlock.push(commitsAhead: commitsAhead, hasUncommitted: hasUncommittedChanges)
    }

    /// True when the line counts show changes that no commit holds; it only matters while
    /// ``commitsAhead`` is 0.
    package var hasUncommittedChanges: Bool {
        changedFiles > 0 || additions > 0 || deletions > 0
    }
}
