#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a git command failed.
package enum GitError: Error, Codable, Sendable, Hashable {
    /// The `git` program is not installed or not in `PATH`.
    case gitNotFound
    /// The repository has no commits yet, so there is no HEAD to work from.
    case noCommits
    /// HEAD is detached where the operation needs a branch.
    case detachedHead
    /// The remote did not accept the push.
    case pushRejected(PushRejection)
    /// A network operation took too long and was stopped.
    case timedOut(command: String)
    /// A merge stopped halfway (`MERGE_HEAD`): only a commit of everything it staged can finish it.
    case mergeInProgress
    /// A rebase stopped halfway in the folder.
    case rebaseInProgress
    /// A cherry-pick stopped halfway in the folder.
    case cherryPickInProgress
    /// Bringing the upstream in stopped on conflicts in `paths`; it was undone, nothing changed.
    case updateConflicted(paths: [String])
    /// A fast-forward found commits of the branch's own the other side lacks; nothing changed.
    case notFastForward
    /// `paths` still hold conflict markers, so they cannot be marked resolved or committed.
    case unresolvedConflicts(paths: [String])
    /// The stopped merge, rebase or cherry-pick (`noun`, as ``GitOperation/Kind/noun`` says) is no longer the one
    /// the user looked at.
    case operationChanged(noun: String)
    /// The file at `path` changed on disk since its resolution was made against it, as when an agent wrote
    /// it meanwhile: nothing was written over it.
    case changedOnDisk(path: String)
    /// A choice would remove the folder `folder` of a conflict, which holds a git repository of its own: its
    /// history would go with it. Nothing was changed.
    case holdsRepository(folder: String)
    /// `path` could not be moved to the Trash, as on a volume without one; nothing more was changed.
    case trashFailed(path: String, message: String)
    /// The target had staged changes right before a squash, which its commit would take along.
    case stagedChanges
    /// A merge without a working copy found `branch` checked out in `folder`: moving the branch would leave
    /// that folder's files behind.
    case checkedOutElsewhere(branch: String, folder: URL)
    /// A rebase was asked into `branch`, which is checked out nowhere: git rebases only where it is.
    case rebaseNeedsCheckout(branch: String)
    /// The HEAD of the worktree at `folder` moved since it was read, so it was not removed.
    case headMoved(folder: URL)
    /// Git exited with an error; `message` is its first line of stderr, `output` all of stderr.
    case commandFailed(command: String, status: Int32, message: String, output: String = "")
}

/// What a diff compares.
package enum DiffTarget: Codable, Sendable, Hashable {
    /// Working tree (staged and unstaged) against HEAD; untracked files are not included.
    case workingTree
    /// Working tree against the point where HEAD forked from `base`: all the work of a branch. After
    /// criss-cross merges, against the fork point `git merge-base` picks.
    case sinceMergeBase(base: String)
    /// HEAD against the same fork point: the branch's commits without what is uncommitted.
    case committedSinceMergeBase(base: String)
    /// A commit against its first parent; a root commit against the empty tree.
    case commit(String)
    /// A merge commit against one of its parents: the files of a parent's group in the Git log.
    case commitAgainst(String, parent: String)
    /// The index against `base`: what is staged on top of it.
    case staged(base: String)
    /// The working tree against the index: what is not staged.
    case unstaged
}

/// Where a file's content is read from.
package enum Revision: Codable, Sendable, Hashable {
    /// The staged version.
    case index
    /// A commit, branch or tag.
    case ref(String)
    /// One side of an unmerged path in the index: 1 the common base, 2 HEAD's, 3 what comes in.
    case stage(Int)
}

/// Which commits `git log` walks and how they are filtered.
package struct LogQuery: Codable, Sendable, Hashable {
    /// Starting points of the walk.
    package enum Scope: Codable, Sendable, Hashable {
        case head
        /// Every branch, remote branch and tag except the stash.
        case all
        /// Revision arguments as git takes them: `main`, `origin/main..HEAD`.
        case revisions([String])
    }

    package var scope: Scope
    /// Author name or email, matched as a fixed substring.
    package var author: String?
    package var since: Date?
    package var until: Date?
    /// Only commits touching these paths, relative to the repository root.
    package var paths: [String]
    package var limit: Int
    package var skip: Int

    package init(
        scope: Scope = .head,
        author: String? = nil,
        since: Date? = nil,
        until: Date? = nil,
        paths: [String] = [],
        limit: Int = 200,
        skip: Int = 0
    ) {
        self.scope = scope
        self.author = author
        self.since = since
        self.until = until
        self.paths = paths
        self.limit = limit
        self.skip = skip
    }
}

/// What to push and where.
package struct PushRequest: Codable, Sendable, Hashable {
    package var remote: String
    /// Local branch to send.
    package var branch: String
    /// Branch name on the remote, `nil` for the same name.
    package var remoteBranch: String?
    /// Records the remote branch as upstream (`-u`).
    package var setUpstream: Bool
    /// Overwrites the remote branch if it has not moved since the last fetch and the local branch took in
    /// what that fetch brought (`--force-if-includes`).
    package var forceWithLease: Bool

    package init(
        remote: String = "origin",
        branch: String,
        remoteBranch: String? = nil,
        setUpstream: Bool = false,
        forceWithLease: Bool = false
    ) {
        self.remote = remote
        self.branch = branch
        self.remoteBranch = remoteBranch
        self.setUpstream = setUpstream
        self.forceWithLease = forceWithLease
    }
}

/// How `pull` or an update combines the remote branch with local commits.
package enum PullMode: Codable, Sendable, Hashable {
    case merge
    case rebase
    /// Only moves the branch forward (`--ff-only`): with commits of its own it fails, changing nothing, with
    /// ``GitError/notFastForward``.
    case fastForward
}

/// How a branch goes into the checked-out branch.
package enum MergeStrategy: Codable, Sendable, Hashable {
    /// Keeps the commits and adds a merge commit, `nil` message for git's default.
    case mergeCommit(message: String?)
    /// Turns the branch into one new commit with `message`.
    case squash(message: String)
    /// Replays the branch on top of the target, then fast-forwards the target.
    ///
    /// The rebase runs in `branchWorktree`, the folder where the branch is checked out:
    /// git does not rebase a branch that is checked out somewhere else.
    case rebase(branchWorktree: URL)
}

/// What became of the uncommitted changes put aside for a merge or a pull.
package enum UncommittedRestore: Codable, Sendable, Hashable {
    /// The working tree was clean.
    case nothingToRestore
    case restored
    /// They clash with the merged files and stay in the stash, under this commit.
    case keptInStash(commit: String)
    /// They wait in the stash under this commit, as the merge was asked to, for `restoreUncommitted`.
    case setAside(commit: String)
}

/// What a merge does with the uncommitted changes of the folder it merges in.
package enum MergeUncommitted: Codable, Sendable, Hashable {
    /// They stay where they are and git's own checks guard them, for a folder where an agent works.
    case leftInPlace
    /// They go into the stash for the merge and come back right after it, when the merge needs that
    /// (``MergeStashReason``); otherwise they stay where they are.
    case stashed
    /// They go into the stash for the merge whatever it changes and stay there,
    /// ``UncommittedRestore/setAside(commit:)``, until `restoreUncommitted` puts them back: for one of several
    /// merges that all go in, or are all undone, before any folder gets its changes back. Undoing a merge
    /// needs a folder without uncommitted changes.
    case stashedUntilRestored
}

/// Why a merge into a checked-out branch puts every uncommitted change of its folder into the stash.
package enum MergeStashReason: Codable, Sendable, Hashable {
    /// The merge changes these uncommitted paths, untracked ones included.
    case changes(paths: [String])
    /// These paths are staged: git merges only over an index that matches HEAD.
    case staged(paths: [String])
}

/// Result of `undoMerge`.
package enum MergeUndo: Codable, Sendable, Hashable {
    /// The branch is back on the commit it had before the merge, the files of the folder it is checked out
    /// in with it.
    case undone
    /// Nothing changed, for this reason.
    case kept(MergeKeptReason)
}

/// Why `undoMerge` left a branch as it is.
package enum MergeKeptReason: Codable, Sendable, Hashable {
    /// The branch is no longer on the merge: it moved on to `head`, or is gone (`nil`).
    case moved(head: String?)
    /// The folder where the branch is checked out has uncommitted changes, at these paths.
    case uncommittedChanges(paths: [String])
    /// The branch is checked out in another folder, whose files moving the branch would leave behind.
    case checkedOutElsewhere(URL)
    /// The merge commit was not made right on the commit to go back to: moving the branch there would drop
    /// the commits between them.
    case notMadeOnPrevious
}

/// Result of `merge`.
package enum MergeOutcome: Codable, Sendable, Hashable {
    /// The branch is in; `head` is the new commit of the target branch.
    case merged(head: String, uncommitted: UncommittedRestore)
    /// Nothing changed: the merge would conflict on these paths, or the rebase stopped on them at one of the
    /// branch's commits and was undone.
    ///
    /// `withUncommittedChanges` is true when the branch merges cleanly into the last
    /// commit and only the uncommitted changes of the target are in the way.
    case conflicted(paths: [String], withUncommittedChanges: Bool)
}

/// The files of a merge commit as the Git log shows them: those the merge changed against every
/// parent, and those of each parent's group.
package struct MergeCommitChanges: Codable, Sendable, Hashable {
    /// The files the merge changed against all its parents (`--cc`), as when a conflict was resolved by hand; their
    /// kinds as against the first parent, with no line counts: git counts a combined diff against that one only.
    package var own: [FileChange]
    /// The merge against each parent, in git's order.
    package var parents: [MergeParentChanges]

    package init(own: [FileChange], parents: [MergeParentChanges]) {
        self.own = own
        self.parents = parents
    }
}

/// A merge commit against one parent: what it brought on top of that parent.
package struct MergeParentChanges: Codable, Sendable, Hashable {
    /// The parent's full hash.
    package var hash: String
    /// The first line of the parent's message.
    package var subject: String
    package var files: [FileChange]

    package init(hash: String, subject: String, files: [FileChange]) {
        self.hash = hash
        self.subject = subject
        self.files = files
    }
}

/// What came of Cherry-pick of the Git log (``GitClient/cherryPick(_:in:)``).
package enum CherryPickOutcome: Codable, Sendable, Hashable {
    /// The commit is applied as `head`, the branch's new commit.
    case done(head: String)
    /// Nothing changed: the branch has the commit's changes already.
    case empty
    /// git stopped on conflicts and waits for Continue or Abort.
    case stopped(GitOperation)
}

/// What came of Merge or Rebase of a branch's menu (``GitClient/integrate(_:_:in:)``).
package enum IntegrationOutcome: Codable, Sendable, Hashable {
    /// It went through; the uncommitted changes set aside for it came back, or stay in the stash.
    case done(uncommitted: UncommittedRestore)
    /// Nothing changed: the branch already holds everything of the target.
    case upToDate
    /// git stopped, on conflicts or at a step of the rebase, and waits for Continue or Abort.
    case stopped(GitOperation)
}

/// How a merge or rebase started in a working copy ended up.
package enum OperationStart: Codable, Sendable, Hashable {
    /// git stopped, conflicted or not: the merge before its commit, the rebase at one of the commits it replays.
    case stopped(GitOperation)
    /// It went through without stopping: the rebase replayed every commit, or the merge had nothing to bring.
    case finished
}

/// What came of a choice that resolved a conflict, beyond the resolution itself.
package enum ConflictChoiceOutcome: Codable, Sendable, Hashable {
    case resolved
    /// The submodule at `path` records the chosen commit, while its folder stays where it was, for `reason`.
    case submoduleLeft(path: String, reason: SubmoduleLeft)
}

/// Why a submodule's folder was not moved to the commit chosen for it.
package enum SubmoduleLeft: Codable, Sendable, Hashable {
    /// The folder is not checked out.
    case notCheckedOut
    /// The folder holds changes or files git does not track.
    case changed
    /// The folder is at a commit neither side nor the base has, as one made in it during the stop.
    case ownCommits
    /// The folder does not have the chosen commit.
    case missingCommit
}

/// What a side of a stopped merge or rebase did to a file it could not merge.
package enum ConflictChange: Codable, Sendable, Hashable {
    case modified
    case added
    /// Deleted, or not there at all: as when the other side added the file under a name of its own.
    case deleted
}

/// A file a stopped merge or rebase could not merge, with what each side did to it.
package struct UnmergedFile: Codable, Sendable, Hashable {
    package var path: String
    package var branch: ConflictChange
    package var incoming: ConflictChange

    package init(path: String, branch: ConflictChange, incoming: ConflictChange) {
        self.path = path
        self.branch = branch
        self.incoming = incoming
    }

    /// Returns what `side` did to the file.
    package func change(on side: ConflictSide) -> ConflictChange {
        switch side {
        case .branch: branch
        case .incoming: incoming
        }
    }
}

/// The upstream of a local branch as its config stores it: `branch.<name>.remote` and `branch.<name>.merge`.
///
/// Kept as written rather than as an ``UpstreamRef``: put back after the branch and its remote branch are both
/// deleted, it must not need `refs/remotes/<remote>/<branch>` to exist, as `--set-upstream-to` does.
package struct BranchTracking: Codable, Sendable, Hashable {
    /// `branch.<name>.remote`: a remote, such as `origin`, or `.` for a local upstream.
    package var remote: String
    /// `branch.<name>.merge`: the branch there, a full ref name such as `refs/heads/x`.
    package var merge: String

    package init(remote: String, merge: String) {
        self.remote = remote
        self.merge = merge
    }
}
