#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A merge, rebase or cherry-pick that stopped halfway in a working copy and waits to be continued or aborted.
package struct GitOperation: Codable, Sendable, Hashable {
    /// Which one stopped.
    package enum Kind: Codable, Sendable, Hashable {
        case merge
        /// Stopped at commit `step` of `total`, the one being replayed now.
        case rebase(step: Int, total: Int)
        /// A cherry-pick of one commit (`CHERRY_PICK_HEAD`) onto the branch checked out.
        case cherryPick

        /// The error of a merge, rebase or cherry-pick asked for while this one waits.
        package var inProgressError: GitError {
            switch self {
            case .merge: .mergeInProgress
            case .rebase: .rebaseInProgress
            case .cherryPick: .cherryPickInProgress
            }
        }

        /// What it is in words: `merge`, `rebase`, `cherry-pick`.
        package var noun: String {
            switch self {
            case .merge: "merge"
            case .rebase: "rebase"
            case .cherryPick: "cherry-pick"
            }
        }
    }

    package var kind: Kind
    /// The branch it runs on, such as `main`; `nil` when it started on a detached HEAD.
    package var branch: String?
    /// What comes in: the branch merged or the one rebased onto, such as `origin/main`; a short hash when
    /// no branch or tag points at it; the short hash of the commit cherry-picked.
    package var incoming: String
    /// The commit that comes in: `MERGE_HEAD`, the one a rebase replays onto, or the one cherry-picked
    /// (`CHERRY_PICK_HEAD`).
    package var incomingCommit: String
    /// Where a rebase started from (`orig-head`) and the ref it rebases (`head-name`); `nil` for a merge.
    package var origHead: String?
    package var headName: String?
    /// The commit a rebase stopped on (`REBASE_HEAD`), the one Skip leaves out; `nil` for a merge and at a
    /// rebase's `exec` or `break` line, where no commit is being replayed.
    package var replayed: ReplayedCommit?
    /// True at a stop after the step already made its commit, as `edit`: `rebase --skip` there only resets
    /// to HEAD, which holds the replayed commit, so nothing would be left out.
    package var isCommitted: Bool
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
    /// What kind of conflict each of ``terminalPaths`` is, by path: it says which choices resolve it.
    package var conflictKinds: [String: ConflictKind]

    package init(
        kind: Kind,
        branch: String?,
        incoming: String,
        incomingCommit: String,
        origHead: String? = nil,
        headName: String? = nil,
        replayed: ReplayedCommit? = nil,
        isCommitted: Bool = false,
        unmergedPaths: [String],
        conflictedPaths: [String],
        terminalPaths: [String] = [],
        conflictKinds: [String: ConflictKind] = [:]
    ) {
        self.kind = kind
        self.branch = branch
        self.incoming = incoming
        self.incomingCommit = incomingCommit
        self.origHead = origHead
        self.headName = headName
        self.replayed = replayed
        self.isCommitted = isCommitted
        self.unmergedPaths = unmergedPaths
        self.conflictedPaths = conflictedPaths
        self.terminalPaths = terminalPaths
        self.conflictKinds = conflictKinds
    }

    /// A key that names the stop: equal for two reads of the same stop (``isSameStop(as:)``).
    package var stopKey: String {
        let step =
            switch kind {
            case .merge: "merge"
            case .rebase(let step, let total): "rebase \(step)/\(total)"
            case .cherryPick: "cherry-pick"
            }
        return [step, incomingCommit, origHead ?? "", headName ?? "", replayed?.hash ?? ""].joined(separator: " ")
    }

    /// Returns true when `other` is the same stop: the same kind and step, the same commit coming in, and
    /// for a rebase the same start, branch and replayed commit.
    ///
    /// Abort, Skip and Continue act only on the stop the user looked at; files resolved since do not count.
    package func isSameStop(as other: GitOperation) -> Bool {
        kind == other.kind && incomingCommit == other.incomingCommit && origHead == other.origHead
            && headName == other.headName && replayed?.hash == other.replayed?.hash
    }

    /// True for a rebase stopped on a commit it has not made yet: Skip can leave that commit out.
    package var canSkip: Bool { isRebase && replayed != nil && !isCommitted }

    /// True for a merge.
    package var isMerge: Bool { kind == .merge }

    /// True for a rebase, which replays the branch's commits onto what comes in, HEAD detached meanwhile.
    package var isRebase: Bool {
        if case .rebase = kind { true } else { false }
    }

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

/// The commit a stopped rebase is replaying: what Skip names and leaves out.
package struct ReplayedCommit: Codable, Sendable, Hashable {
    /// The full hash.
    package var hash: String
    /// The first line of its message.
    package var subject: String

    package init(hash: String, subject: String) {
        self.hash = hash
        self.subject = subject
    }
}
