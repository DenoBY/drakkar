import DrakkarModel
import Foundation

/// What Review compares a copy with: the `Uncommitted | vs <base>` switch of its header, or a commit opened from
/// the Git log, which a chip stands for in the switch's place.
package enum ReviewComparison: Sendable, Hashable {
    /// Only what is not committed yet: the working tree against HEAD.
    case uncommitted
    /// Everything since the branch left its base: commits, pushed or not, and uncommitted changes.
    case sinceBase
    /// One commit against its first parent, a root commit against the empty tree; read-only.
    case commit(Commit)

    /// The commit shown, `nil` for the copy's own changes.
    package var commit: Commit? {
        if case .commit(let commit) = self { commit } else { nil }
    }

    /// The comparison a copy starts with: your branch shows what is not committed, a workspace all its work.
    static func initial(isMain: Bool) -> ReviewComparison {
        isMain ? .uncommitted : .sinceBase
    }

    /// The comparison a copy of this kind starts with: your branch what is not committed; a workspace, an
    /// agent's copy and an external worktree all their work since the base.
    static func initial(kind: WorktreeKind) -> ReviewComparison {
        if case .main = kind { .uncommitted } else { .sinceBase }
    }
}

/// The base "vs" compares a branch with, found rather than stored, and where it was found.
package nonisolated struct ReviewBase: Sendable, Hashable {
    /// Where a base comes from.
    package enum Source: Sendable, Hashable {
        /// The branch's own copy on origin: the view is what is not pushed yet.
        case notPushed
        /// The repository's default branch: the one `origin/HEAD` points to, else `main` or `master`.
        case defaultBranch
        /// The branch a workspace merges into: the main checkout's, or the one it was made from.
        case mainCheckout
        /// The branch (or HEAD) of the copy an agent's copy was made from.
        case parentWorkspace
        /// The ref a project's worktree in a workspace of a folder of several was made from.
        case workspaceBase
    }

    /// A branch name as git takes it: `main`, `origin/main`.
    package var name: String
    package var source: Source
    /// What the "vs" switch calls the base instead of its branch name: `vs <parent> (parent)`.
    package var label: String?

    package init(name: String, source: Source, label: String? = nil) {
        self.name = name
        self.source = source
        self.label = label
    }

    /// Why the base was found, next to it in the base list: `not pushed yet`, `default branch`.
    package var note: String {
        switch source {
        case .notPushed: "not pushed yet"
        case .defaultBranch: "default branch"
        case .mainCheckout: "merges here"
        case .parentWorkspace: "parent"
        case .workspaceBase: "workspace base"
        }
    }
}

/// What the base of a branch is found from.
nonisolated struct ReviewBaseLookup {
    /// The parent of an agent's copy.
    struct Parent: Sendable, Hashable {
        /// The name Review shows for it.
        var name: String
        /// Its branch, or its HEAD commit when HEAD is detached.
        var ref: String
    }

    /// The branch checked out in the copy, `nil` when HEAD is detached.
    var branch: String?
    /// True for the main checkout, your branch.
    var isMain: Bool
    /// The copy an agent's copy or a child workspace was made from, `nil` for any other copy.
    var parent: Parent?
    /// The branch `origin/HEAD` points to, without the remote; `main` or `master` when origin has no HEAD.
    var defaultBranch: String?
    /// True when origin has no HEAD, so ``defaultBranch`` is a guess.
    var defaultBranchIsGuessed = false
    /// The branch Merge goes into: the main checkout's, or the one a workspace was made from.
    var mainBranch: String?
    /// The ref a project's worktree in a workspace of a folder of several was made from, `nil` elsewhere.
    var workspaceBase: String?
    /// Local and remote branch names of the repository.
    var branches: Set<String>

    /// Finds the base: an agent's copy or a child workspace takes its parent's branch.
    ///
    /// A workspace takes the branch Merge goes into, and the repository's default branch last; your branch
    /// takes the default branch before the main checkout's. On the base itself, its copy on `remote`. Without
    /// `origin/HEAD`, a branch that may be the default one is: `master` beside an old `main` shows what is not
    /// pushed.
    ///
    /// - Parameter remote: The remote the default branch and the copies come from.
    /// - Returns: The base, `nil` when the branch is its own base and has no copy on the remote.
    func base(remote: String) -> ReviewBase? {
        let ownDefault = branch.flatMap { defaultBranchIsGuessed && Self.conventionalDefaults.contains($0) ? $0 : nil }
        let byDefault = (ownDefault ?? defaultBranch).map { ReviewBase(name: $0, source: .defaultBranch) }
        let kept = workspaceBase.map { ReviewBase(name: $0, source: .workspaceBase) }
        let byMerge = kept ?? mainBranch.map { ReviewBase(name: $0, source: .mainCheckout) }
        if let parent, parent.ref != branch {
            return ReviewBase(name: parent.ref, source: .parentWorkspace, label: "vs \(parent.name) (parent)")
        }
        let candidates = isMain ? [byDefault, byMerge] : [byMerge, byDefault]
        for candidate in candidates.compactMap(\.self) {
            let remoteCopy = "\(remote)/\(candidate.name)"
            if candidate.name == branch {
                return branches.contains(remoteCopy) ? ReviewBase(name: remoteCopy, source: .notPushed) : nil
            }
            // The main checkout's branch is checked out, so it is there even when refs were not read.
            let isCheckedOut = [.mainCheckout, .workspaceBase].contains(candidate.source)
            if isCheckedOut || branches.contains(candidate.name) { return candidate }
            if branches.contains(remoteCopy) { return ReviewBase(name: remoteCopy, source: candidate.source) }
        }
        return nil
    }

    /// The branches that may be a repository's default one when origin does not name it.
    static let conventionalDefaults: Set<String> = ["main", "master"]
}
