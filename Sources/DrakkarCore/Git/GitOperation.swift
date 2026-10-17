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
    /// The commit that comes in: `MERGE_HEAD`, or the one a rebase replays onto.
    package var incomingCommit: String
    /// Where a rebase started from (`orig-head`) and the ref it rebases (`head-name`); `nil` for a merge.
    package var origHead: String?
    package var headName: String?
    /// Files git could not merge, whether resolved in the work tree or not: an abort loses their resolutions.
    package var unmergedPaths: [String]
    /// The ones of ``unmergedPaths`` not resolved yet: Continue waits for them.
    ///
    /// A conflict in a text file is resolved once its markers are gone; any other kind only once `git add`
    /// or `git rm` took it out of the unmerged ones.
    package var conflictedPaths: [String]
    /// The ones of ``conflictedPaths`` that no edit of the file resolves: a side's deletion, a binary file,
    /// a file merged without markers (`.gitattributes`), a submodule, a symlink, a file against a folder.
    package var terminalPaths: [String]

    package init(
        kind: Kind,
        branch: String?,
        incoming: String,
        incomingCommit: String,
        origHead: String? = nil,
        headName: String? = nil,
        unmergedPaths: [String],
        conflictedPaths: [String],
        terminalPaths: [String] = []
    ) {
        self.kind = kind
        self.branch = branch
        self.incoming = incoming
        self.incomingCommit = incomingCommit
        self.origHead = origHead
        self.headName = headName
        self.unmergedPaths = unmergedPaths
        self.conflictedPaths = conflictedPaths
        self.terminalPaths = terminalPaths
    }

    /// A key that names the stop: equal for two reads of the same stop (``isSameStop(as:)``).
    package var stopKey: String {
        let step =
            switch kind {
            case .merge: "merge"
            case .rebase(let step, let total): "rebase \(step)/\(total)"
            }
        return [step, incomingCommit, origHead ?? "", headName ?? ""].joined(separator: " ")
    }

    /// Returns true when `other` is the same stop: the same kind and step, the same commit coming in, and
    /// for a rebase the same start and branch.
    ///
    /// Abort and Continue act only on the stop the user looked at; files resolved since do not count.
    package func isSameStop(as other: GitOperation) -> Bool {
        kind == other.kind && incomingCommit == other.incomingCommit && origHead == other.origHead
            && headName == other.headName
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
