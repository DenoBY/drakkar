import DrakkarCore
import Foundation

/// Why a git command failed.
package enum GitError: Error, Sendable, Hashable {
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
    /// Git exited with an error; `message` is its first line of stderr.
    case commandFailed(command: String, status: Int32, message: String)
}

/// Why the remote turned down a push.
package enum PushRejection: Sendable, Hashable {
    /// The remote branch has commits the local one lacks: update first.
    case needsUpdate
    /// `--force-with-lease` found the remote branch moved since the last fetch.
    case staleLease
    /// A hook or branch protection on the remote refused it.
    case remote(reason: String)
}

/// What a diff compares.
package enum DiffTarget: Sendable, Hashable {
    /// Working tree (staged and unstaged) against HEAD; untracked files are not included.
    case workingTree
    /// Working tree against the point where HEAD forked from `base`: all the work of a branch.
    case sinceMergeBase(base: String)
    /// A commit against its first parent; a root commit against the empty tree.
    case commit(String)
}

/// Where a file's content is read from.
package enum Revision: Sendable, Hashable {
    /// The staged version.
    case index
    /// A commit, branch or tag.
    case ref(String)
}

/// Lines added and removed in one file; `nil` for binary files.
package struct LineCounts: Sendable, Hashable {
    package var additions: Int?
    package var deletions: Int?

    package init(additions: Int?, deletions: Int?) {
        self.additions = additions
        self.deletions = deletions
    }
}

/// Which commits `git log` walks and how they are filtered.
package struct LogQuery: Sendable, Hashable {
    /// Starting points of the walk.
    package enum Scope: Sendable, Hashable {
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

/// A local branch, remote branch or tag from `git for-each-ref`.
package struct BranchRef: Sendable, Hashable {
    /// Short name: `main`, `origin/main`, `v1.0`.
    package var name: String
    /// Full name: `refs/heads/main`.
    package var fullName: String
    /// `.local`, `.remote` or `.tag`.
    package var kind: Ref.Kind
    /// Commit the ref points to (peeled for annotated tags).
    package var target: String
    /// Short upstream name of a local branch, such as `origin/main`.
    package var upstream: String?
    /// True for the branch checked out in this working copy.
    package var isCurrent: Bool
    /// Commit date of `target`.
    package var date: Date?

    package init(
        name: String,
        fullName: String,
        kind: Ref.Kind,
        target: String,
        upstream: String? = nil,
        isCurrent: Bool = false,
        date: Date? = nil
    ) {
        self.name = name
        self.fullName = fullName
        self.kind = kind
        self.target = target
        self.upstream = upstream
        self.isCurrent = isCurrent
        self.date = date
    }
}

/// What to push and where.
package struct PushRequest: Sendable, Hashable {
    package var remote: String
    /// Local branch to send.
    package var branch: String
    /// Branch name on the remote, `nil` for the same name.
    package var remoteBranch: String?
    /// Records the remote branch as upstream (`-u`).
    package var setUpstream: Bool
    /// Overwrites the remote branch if it has not moved since the last fetch.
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

/// How `pull` combines the remote branch with local commits.
package enum PullMode: Sendable, Hashable {
    case merge
    case rebase
}

/// Result of a conflict check made without touching the working tree.
package enum MergeCheck: Sendable, Hashable {
    /// The merge would succeed; `tree` is the resulting tree.
    case clean(tree: String)
    /// The merge would stop on these paths.
    case conflicted(paths: [String])
}

/// How a branch goes into the checked-out branch.
package enum MergeStrategy: Sendable, Hashable {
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

/// What became of the uncommitted changes put aside for a merge.
package enum UncommittedRestore: Sendable, Hashable {
    /// The working tree was clean.
    case nothingToRestore
    case restored
    /// They clash with the merged files and stay in the stash, under this commit.
    case keptInStash(commit: String)
}

/// Result of `merge`.
package enum MergeOutcome: Sendable, Hashable {
    /// The branch is in; `head` is the new commit of the target branch.
    case merged(head: String, uncommitted: UncommittedRestore)
    /// Nothing changed: the merge would conflict on these paths.
    ///
    /// `withUncommittedChanges` is true when the branch merges cleanly into the last
    /// commit and only the uncommitted changes of the target are in the way.
    case conflicted(paths: [String], withUncommittedChanges: Bool)
}
