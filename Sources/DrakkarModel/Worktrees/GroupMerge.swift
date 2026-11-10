#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How one project of a workspace of several repositories came out of a Merge, Push or pull request.
package struct GroupProjectEnd: Sendable, Hashable, Codable {
    package enum State: Sendable, Hashable, Codable {
        /// Merged into its target with this many commits.
        case merged(commits: Int)
        /// Merged, then moved back to where its target was, as a later project failed.
        case putBack
        /// Merged and left so although a later project failed: why it was not put back.
        case kept(String)
        /// Its merge would conflict on these files; nothing of it went in.
        case conflicted([ConflictFile], withUncommittedChanges: Bool)
        /// Its merge, push or pull request failed: git's or gh's reason.
        case failed(String)
        /// Nothing was tried: an earlier project stopped the merge.
        case notReached
        /// Pushed to origin as this branch.
        case pushed(remoteBranch: String)
        /// Its pull request is open.
        case pullRequest(number: Int, url: URL)
    }

    /// The project's name: `web`.
    package var project: String
    /// The branch it merges or its pull request goes into: `main`.
    package var target: String
    package var state: State
    /// The stash commit the target's uncommitted changes stay in when they could not come back.
    package var stash: String?
    /// The commit a merge made the target, once the project went in.
    package var commit: String?

    package init(project: String, target: String, state: State, stash: String? = nil) {
        self.project = project
        self.target = target
        self.state = state
        self.stash = stash
    }

    /// True when the project is as the action wanted: merged, pushed or with its pull request.
    package var succeeded: Bool {
        switch state {
        case .merged, .pushed, .pullRequest: true
        default: false
        }
    }

    /// True for a project merged and left so although a later one failed.
    package var isKept: Bool {
        if case .kept = state { return true }
        return false
    }
}

/// Why a merged project of a workspace of several repositories stays merged once a later one failed: `main moved on`.
package enum GroupMergeKept {
    /// The sentence of `reason` about `target`.
    package static func sentence(_ reason: MergeKeptReason, target: String) -> String {
        switch reason {
        case .moved(let head?): "\(target) moved on to \(head.prefix(7)) since"
        case .moved(nil): "\(target) is gone"
        case .uncommittedChanges(let paths): "\(target) has uncommitted changes: " + paths.joined(separator: ", ")
        case .checkedOutElsewhere(let folder): "\(target) is checked out in \(folder.lastPathComponent) now"
        case .notMadeOnPrevious: "\(target) took other commits right before the merge"
        }
    }
}
