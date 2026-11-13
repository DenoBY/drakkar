#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Branches starred in the branch menu and the Git log tree, kept by Drakkar per project, never in git.
///
/// The default branch, local and on the remote, is a favourite from the start, until the user takes
/// its star off. Each ref is starred on its own: `main` and `origin/main` are two stars.
package struct BranchFavourites: Sendable, Hashable {
    /// Full names of the refs the user starred: `refs/heads/feature/x`, `refs/remotes/origin/main`.
    package var starred: Set<String>
    /// Full names of default refs the user took the star off.
    package var unstarred: Set<String>

    package init(starred: Set<String> = [], unstarred: Set<String> = []) {
        self.starred = starred
        self.unstarred = unstarred
    }

    /// The refs that are favourites until unstarred: the default branch and its copy on `remote`.
    ///
    /// - Parameters:
    ///   - defaultBranch: The branch `<remote>/HEAD` names, else `main` or `master`; `nil` before it
    ///     is read or when there is none, and then `main` and `master` stand in for it.
    ///   - remote: The remote whose default it is, such as `origin`.
    /// - Returns: Full ref names: `refs/heads/main`, `refs/remotes/origin/main`.
    package static func defaults(defaultBranch: String?, remote: String) -> Set<String> {
        let names = defaultBranch.map { [$0] } ?? ["main", "master"]
        return Set(names.flatMap { ["refs/heads/\($0)", "refs/remotes/\(remote)/\($0)"] })
    }

    /// True when the ref named `fullName` carries a star.
    package func contains(_ fullName: String, defaults: Set<String>) -> Bool {
        starred.contains(fullName) || (defaults.contains(fullName) && !unstarred.contains(fullName))
    }

    /// Puts the star on the ref named `fullName`, or takes it off.
    package mutating func toggle(_ fullName: String, defaults: Set<String>) {
        if contains(fullName, defaults: defaults) {
            starred.remove(fullName)
            if defaults.contains(fullName) { unstarred.insert(fullName) }
        } else {
            unstarred.remove(fullName)
            if !defaults.contains(fullName) { starred.insert(fullName) }
        }
    }

    /// Splits `refs` into the favourites, default refs first, and the rest, each in the given order.
    package func split(_ refs: [BranchRef], defaults: Set<String>) -> (favourites: [BranchRef], others: [BranchRef]) {
        let favourites = refs.filter { contains($0.fullName, defaults: defaults) }
        let byDefault = favourites.filter { defaults.contains($0.fullName) }
        let others = refs.filter { !contains($0.fullName, defaults: defaults) }
        return (byDefault + favourites.filter { !defaults.contains($0.fullName) }, others)
    }

    /// Drops the stars of branches that are gone, so a branch made again later under the same name
    /// starts without one.
    ///
    /// - Parameter refs: Every branch of the repository as just read; an empty list is no proof of
    ///   anything, as an unreadable repository lists nothing, and keeps every star.
    /// - Returns: True when a star was dropped.
    @discardableResult
    package mutating func prune(keeping refs: [BranchRef]) -> Bool {
        guard !refs.isEmpty, !starred.isEmpty else { return false }
        let kept = starred.intersection(refs.map(\.fullName))
        guard kept != starred else { return false }
        starred = kept
        return true
    }
}

/// Where a branch stands against its upstream.
package enum UpstreamState: Sendable, Hashable {
    /// No upstream is set: the branch is not on a remote yet, or HEAD is detached.
    case unset
    /// The upstream is set, such as `origin/main`, but its remote branch was deleted.
    case gone(String)
    /// The upstream, such as `origin/main`, that the ahead and behind counts compare with.
    case tracking(String)
}

extension StatusSnapshot {
    /// The upstream of ``branch`` and whether it still exists.
    package var upstreamState: UpstreamState {
        guard let upstream else { return .unset }
        return isUpstreamGone ? .gone(upstream) : .tracking(upstream)
    }
}
