import DrakkarCore
import Foundation

/// What Review compares a copy with: the `Uncommitted | vs <base>` switch of its header.
package enum ReviewComparison: Sendable, Hashable {
    /// Only what is not committed yet: the working tree against HEAD.
    case uncommitted
    /// Everything since the branch left its base: commits, pushed or not, and uncommitted changes.
    case sinceBase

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
        /// The branch the pull request of this branch goes into.
        case pullRequest(number: Int)
        /// The repository's default branch: the one `origin/HEAD` points to, else `main` or `master`.
        case defaultBranch
        /// The branch a workspace merges into: the main checkout's, or the one it was made from.
        case mainCheckout
        /// The branch (or HEAD) of the copy an agent's copy was made from.
        case parentWorkspace
        /// The ref a member of a linked workspace was made from, kept in the link.
        case linkedBase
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

    /// Why the base was found, next to it in the base list: `not pushed yet`, `PR #12 target`.
    package var note: String {
        switch source {
        case .notPushed: "not pushed yet"
        case .pullRequest(let number): "PR #\(number) target"
        case .defaultBranch: "default branch"
        case .mainCheckout: "merges here"
        case .parentWorkspace: "parent"
        case .linkedBase: "linked workspace base"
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
    /// The target of the branch's open pull request, as GitHub names it.
    var pullRequest: ReviewBase?
    /// The branch `origin/HEAD` points to, without the remote; `main` or `master` when origin has no HEAD.
    var defaultBranch: String?
    /// The branch Merge goes into: the main checkout's, or the one a workspace was made from.
    var mainBranch: String?
    /// The base stored for the copy in its linked workspace, `nil` for a copy outside any link.
    var linkedBase: String?
    /// The ref a project's worktree in a workspace of a folder of several was made from, `nil` elsewhere.
    var workspaceBase: String?
    /// Local and remote branch names of the repository.
    var branches: Set<String>

    /// Finds the base: an agent's copy or a child workspace takes its parent's branch; any other copy
    /// the target of its pull request first.
    ///
    /// A workspace then takes the branch Merge goes into, and the repository's default
    /// branch last; your branch takes the default branch before the main checkout's. On the base itself,
    /// its copy on `remote`.
    ///
    /// - Parameter remote: The remote the default branch and the copies come from.
    /// - Returns: The base, `nil` when the branch is its own base and has no copy on the remote.
    func base(remote: String) -> ReviewBase? {
        let byDefault = defaultBranch.map { ReviewBase(name: $0, source: .defaultBranch) }
        let kept =
            linkedBase.map { ReviewBase(name: $0, source: .linkedBase) }
            ?? workspaceBase.map { ReviewBase(name: $0, source: .workspaceBase) }
        let byMerge = kept ?? mainBranch.map { ReviewBase(name: $0, source: .mainCheckout) }
        if let parent, parent.ref != branch {
            return ReviewBase(name: parent.ref, source: .parentWorkspace, label: "vs \(parent.name) (parent)")
        }
        let candidates = [pullRequest] + (isMain ? [byDefault, byMerge] : [byMerge, byDefault])
        for candidate in candidates.compactMap(\.self) {
            let remoteCopy = "\(remote)/\(candidate.name)"
            if candidate.name == branch {
                return branches.contains(remoteCopy) ? ReviewBase(name: remoteCopy, source: .notPushed) : nil
            }
            // The main checkout's branch is checked out, so it is there even when refs were not read.
            let isCheckedOut = [.mainCheckout, .linkedBase, .workspaceBase].contains(candidate.source)
            if isCheckedOut || branches.contains(candidate.name) { return candidate }
            if branches.contains(remoteCopy) { return ReviewBase(name: remoteCopy, source: candidate.source) }
        }
        return nil
    }
}
