import Foundation

/// A merge or rebase that stopped halfway in a working copy and waits to be continued or aborted.
package struct GitOperation: Sendable, Hashable {
    /// Which one stopped.
    package enum Kind: Sendable, Hashable {
        case merge
        /// Stopped at commit `step` of `total`, the one being replayed now.
        case rebase(step: Int, total: Int)
    }

    package var kind: Kind
    /// The branch it runs on, such as `main`; `nil` when it started on a detached HEAD.
    package var branch: String?
    /// What comes in: the branch merged or the one rebased onto, such as `origin/main`; a short hash when
    /// no branch or tag points at it.
    package var incoming: String
    /// Files git could not merge, whether resolved in the work tree or not: an abort loses their resolutions.
    package var unmergedPaths: [String]
    /// The ones of ``unmergedPaths`` that still hold conflict markers: Continue waits for them.
    package var conflictedPaths: [String]

    package init(kind: Kind, branch: String?, incoming: String, unmergedPaths: [String], conflictedPaths: [String]) {
        self.kind = kind
        self.branch = branch
        self.incoming = incoming
        self.unmergedPaths = unmergedPaths
        self.conflictedPaths = conflictedPaths
    }

    /// True for a merge, false for a rebase.
    package var isMerge: Bool { kind == .merge }

    /// True while a file still holds conflict markers.
    package var hasConflicts: Bool { !conflictedPaths.isEmpty }

    /// Length of the hash shown when no ref names the incoming commit.
    private static let shortHash = 7

    /// Returns the name to show for `commit`, the commit that comes in.
    ///
    /// The upstream of `branch` comes first, as `git pull` merges it; then local branches, remote branches
    /// and tags in git's order; a short hash when none points at the commit.
    /// - Parameters:
    ///   - commit: The full hash of `MERGE_HEAD` or of the commit a rebase replays onto.
    ///   - branch: The branch the merge or rebase runs on; it does not name what comes in.
    ///   - refs: Every branch, remote branch and tag of the repository.
    /// - Returns: A ref name, such as `origin/main`, or the first characters of `commit`.
    package static func incomingName(of commit: String, branch: String?, refs: [BranchRef]) -> String {
        let pointing = refs.filter { $0.target == commit && !($0.kind == .local && $0.name == branch) }
        let upstream = refs.first { $0.kind == .local && $0.name == branch }?.upstream
        if let upstream, pointing.contains(where: { $0.kind == .remote && $0.name == upstream }) { return upstream }
        for kind in [Ref.Kind.local, .remote, .tag] {
            if let ref = pointing.first(where: { $0.kind == kind }) { return ref.name }
        }
        return String(commit.prefix(shortHash))
    }
}
