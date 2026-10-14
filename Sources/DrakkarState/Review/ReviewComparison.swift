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
}

/// The base "vs" compares a branch with, found rather than stored, and where it was found.
package nonisolated struct ReviewBase: Sendable, Hashable {
    /// Where a base comes from.
    package enum Source: Sendable, Hashable {
        /// The branch's own copy on origin: the view is what is not pushed yet.
        case notPushed
        /// The branch the pull request of this branch goes into.
        case pullRequest(number: Int)
        /// The repository's default branch, which `origin/HEAD` points to.
        case defaultBranch
        /// The branch of the main checkout, which workspaces merge into.
        case mainCheckout
    }

    /// A branch name as git takes it: `main`, `origin/main`.
    package var name: String
    package var source: Source

    package init(name: String, source: Source) {
        self.name = name
        self.source = source
    }

    /// Why the base was found, next to it in the base list: `not pushed yet`, `PR #12 target`.
    package var note: String {
        switch source {
        case .notPushed: "not pushed yet"
        case .pullRequest(let number): "PR #\(number) target"
        case .defaultBranch: "default branch"
        case .mainCheckout: "merges here"
        }
    }
}

/// What the base of a branch is found from.
nonisolated struct ReviewBaseLookup {
    /// The branch checked out in the copy, `nil` when HEAD is detached.
    var branch: String?
    /// True for the main checkout, your branch.
    var isMain: Bool
    /// The target of the branch's open pull request, as GitHub names it.
    var pullRequest: ReviewBase?
    /// The branch `origin/HEAD` points to, without the remote.
    var defaultBranch: String?
    /// The main checkout's branch.
    var mainBranch: String?
    /// Local and remote branch names of the repository.
    var branches: Set<String>

    /// Finds the base, the target of the pull request first.
    ///
    /// A workspace then takes the main checkout's branch, where Merge goes, and the repository's default
    /// branch last; your branch takes the default branch before the main checkout's. On the base itself,
    /// its copy on `remote`.
    ///
    /// - Parameter remote: The remote the default branch and the copies come from.
    /// - Returns: The base, `nil` when the branch is its own base and has no copy on the remote.
    func base(remote: String) -> ReviewBase? {
        let byDefault = defaultBranch.map { ReviewBase(name: $0, source: .defaultBranch) }
        let byMerge = mainBranch.map { ReviewBase(name: $0, source: .mainCheckout) }
        let candidates = [pullRequest] + (isMain ? [byDefault, byMerge] : [byMerge, byDefault])
        for candidate in candidates.compactMap(\.self) {
            let remoteCopy = "\(remote)/\(candidate.name)"
            if candidate.name == branch {
                return branches.contains(remoteCopy) ? ReviewBase(name: remoteCopy, source: .notPushed) : nil
            }
            // The main checkout's branch is checked out, so it is there even when refs were not read.
            if candidate.source == .mainCheckout || branches.contains(candidate.name) { return candidate }
            if branches.contains(remoteCopy) { return ReviewBase(name: remoteCopy, source: candidate.source) }
        }
        return nil
    }
}
