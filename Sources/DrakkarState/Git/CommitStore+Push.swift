import DrakkarModel

/// Where Commit and Push sends the commit once it is made.
package enum PushAfterCommit: Sendable, Hashable {
    /// Push… of the copy, with `--force-with-lease` after an amend of a pushed commit.
    case push(force: Bool)
    /// A workspace's first push, under its readable name, as its row's Push branch does.
    case firstPushOfWorkspace

    /// Push… for the main checkout and a branch with an upstream; a workspace's branch without one goes out first.
    package init(isMain: Bool, upstream: String?, amendsPushedCommit: Bool) {
        self = isMain || upstream != nil ? .push(force: amendsPushedCommit) : .firstPushOfWorkspace
    }
}

extension CommitStore {
    /// Where Commit and Push sends the commit just made.
    package var pushAfterCommit: PushAfterCommit {
        PushAfterCommit(isMain: copy.isMain, upstream: upstream, amendsPushedCommit: isAmending && lastCommitIsPushed)
    }
}
