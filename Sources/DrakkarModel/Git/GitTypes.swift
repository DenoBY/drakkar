#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a file differs from the base it is compared with.
package enum FileChangeKind: String, Sendable, Hashable, Codable {
    case added
    case modified
    case deleted
    case renamed
    case copied
    case untracked
    case conflicted
}

/// One changed file in a working copy or a commit.
package struct FileChange: Sendable, Hashable, Codable {
    /// Path relative to the repository root.
    package var path: String
    /// Previous path for renames and copies.
    package var oldPath: String?
    package var kind: FileChangeKind
    /// True when the change is in the index.
    package var isStaged: Bool
    package var additions: Int?
    package var deletions: Int?

    package init(
        path: String,
        oldPath: String? = nil,
        kind: FileChangeKind,
        isStaged: Bool = false,
        additions: Int? = nil,
        deletions: Int? = nil
    ) {
        self.path = path
        self.oldPath = oldPath
        self.kind = kind
        self.isStaged = isStaged
        self.additions = additions
        self.deletions = deletions
    }
}

/// Branch and file state of a working copy (`git status --porcelain=v2 --branch`).
package struct StatusSnapshot: Codable, Sendable, Hashable {
    /// `nil` when HEAD is detached.
    package var branch: String?
    /// `nil` before the first commit.
    package var head: String?
    /// The configured upstream, such as `origin/main`, even when its remote branch is gone.
    package var upstream: String?
    /// True when the upstream is configured but its remote-tracking branch is gone, as after the
    /// remote branch was deleted and `fetch --prune` ran.
    package var isUpstreamGone: Bool
    package var ahead: Int
    package var behind: Int
    package var changes: [FileChange]
    /// Ignored paths, listed only when status runs with `--ignored`.
    package var ignored: [String]
    /// What git says of each unmerged path, in git's order; ``changes`` lists them as `.conflicted`.
    package var unmerged: [UnmergedEntry]

    package init(
        branch: String?,
        head: String?,
        upstream: String? = nil,
        isUpstreamGone: Bool = false,
        ahead: Int = 0,
        behind: Int = 0,
        changes: [FileChange] = [],
        ignored: [String] = [],
        unmerged: [UnmergedEntry] = []
    ) {
        self.branch = branch
        self.head = head
        self.upstream = upstream
        self.isUpstreamGone = isUpstreamGone
        self.ahead = ahead
        self.behind = behind
        self.changes = changes
        self.ignored = ignored
        self.unmerged = unmerged
    }

    /// The upstream when its remote-tracking branch exists: a gone one cannot be compared, pulled or
    /// pushed against, so it counts as none.
    package var existingUpstream: String? {
        isUpstreamGone ? nil : upstream
    }

    /// The files an update may set aside in the stash: changes to tracked files; untracked ones stay put.
    package var stashablePaths: Set<String> {
        Set(changes.filter { $0.kind != .untracked }.map(\.path))
    }
}

/// An unmerged path as `git status --porcelain=v2` prints it: a `u` record.
package struct UnmergedEntry: Codable, Sendable, Hashable {
    /// Mode git writes for a stage the path is absent from.
    private static let absent = "000000"
    /// Modes of a regular file, plain and executable.
    private static let regularFile: Set<String> = ["100644", "100755"]

    package var path: String
    /// What each side did: `UU` both modified, `AA` both added, `DU` / `UD` deleted by one side,
    /// `AU` / `UA` added by one side, `DD` deleted by both.
    package var code: String
    /// True for a submodule (`S…` in the record).
    package var isSubmodule: Bool
    /// Mode of the common base (stage 1), as git prints it.
    package var baseMode: String
    /// Mode of our side (stage 2).
    package var oursMode: String
    /// Mode of their side (stage 3).
    package var theirsMode: String
    /// Mode of the file in the work tree.
    package var workTreeMode: String
    /// Object of the common base (stage 1); all zeros where the stage is absent.
    package var baseObject: String
    /// Object of our side (stage 2).
    package var oursObject: String
    /// Object of their side (stage 3).
    package var theirsObject: String

    package init(
        path: String,
        code: String,
        isSubmodule: Bool = false,
        baseMode: String = "100644",
        oursMode: String = "100644",
        theirsMode: String = "100644",
        workTreeMode: String = "100644",
        baseObject: String = "",
        oursObject: String = "",
        theirsObject: String = ""
    ) {
        self.path = path
        self.code = code
        self.isSubmodule = isSubmodule
        self.baseMode = baseMode
        self.oursMode = oursMode
        self.theirsMode = theirsMode
        self.workTreeMode = workTreeMode
        self.baseObject = baseObject
        self.oursObject = oursObject
        self.theirsObject = theirsObject
    }

    /// Returns the mode of stage `stage` (1 base, 2 ours, 3 theirs), as git prints it.
    package func mode(at stage: Int) -> String {
        switch stage {
        case 1: baseMode
        case 2: oursMode
        default: theirsMode
        }
    }

    /// Returns the object of stage `stage` (1 base, 2 ours, 3 theirs).
    package func object(at stage: Int) -> String {
        switch stage {
        case 1: baseObject
        case 2: oursObject
        default: theirsObject
        }
    }

    /// Returns true when stage `stage` holds the path.
    package func has(stage: Int) -> Bool {
        mode(at: stage) != Self.absent
    }

    /// The objects of the stages that hold the path: what git keeps of it, so nothing else is lost by removing a
    /// file that holds one of them.
    package var stageObjects: Set<String> {
        Set((1...3).filter(has(stage:)).map(object(at:)))
    }

    /// Returns true when the `merge` attribute of a path, as `git check-attr` prints its value, lets git
    /// merge it line by line with conflict markers: unspecified, set, or the `text` driver.
    ///
    /// `unset` (`-merge`, `binary`), the `binary` driver or a driver of the user's own leave one side
    /// in the file without markers, so the file cannot show whether it was resolved; so does a path git
    /// printed no value for (`nil`), which is not trusted either.
    package static func mergesWithMarkers(attribute value: String?) -> Bool {
        guard let value else { return false }
        return ["unspecified", "set", "text"].contains(value)
    }

    /// True when both sides changed or added the content of a regular file and the work tree holds one:
    /// the only conflict whose resolution can be read from the file itself, if git merged it with markers
    /// (``mergesWithMarkers(attribute:)``).
    ///
    /// A side's deletion, a submodule, a symlink or a file against a folder needs `git add` or `git rm`.
    package var isContentConflict: Bool {
        guard !isSubmodule, [oursMode, theirsMode, workTreeMode].allSatisfy(Self.regularFile.contains) else {
            return false
        }
        switch code {
        case "UU": return Self.regularFile.contains(baseMode)
        case "AA": return baseMode == Self.absent
        default: return false
        }
    }
}

/// A branch, tag or HEAD pointer shown next to a commit.
package struct Ref: Sendable, Hashable, Codable {
    package enum Kind: String, Sendable, Hashable, Codable {
        /// The checked-out branch, or `HEAD` itself when detached.
        case head
        case local
        case remote
        case tag
    }

    package var name: String
    package var kind: Kind

    package init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
    }
}

/// A commit in the Git log.
package struct Commit: Sendable, Hashable, Codable, Identifiable {
    package var id: String { hash }
    package var hash: String
    package var parents: [String]
    package var author: String
    package var email: String
    package var date: Date
    package var subject: String
    package var refs: [Ref]
    /// The project of a folder of several repositories the commit is from; `nil` in a single repository.
    package var project: String?

    package init(
        hash: String,
        parents: [String],
        author: String,
        email: String,
        date: Date,
        subject: String,
        refs: [Ref] = [],
        project: String? = nil
    ) {
        self.hash = hash
        self.parents = parents
        self.author = author
        self.email = email
        self.date = date
        self.subject = subject
        self.refs = refs
        self.project = project
    }
}

/// Added and removed line counts of one file (`git diff --numstat`).
package struct DiffStat: Codable, Sendable, Hashable {
    /// Path relative to the repository root; the new path for renames.
    package var path: String
    /// Previous path for renames and copies.
    package var oldPath: String?
    /// `nil` for binary files.
    package var additions: Int?
    /// `nil` for binary files.
    package var deletions: Int?

    /// True when git printed `-` instead of counts.
    package var isBinary: Bool { additions == nil && deletions == nil }

    package init(path: String, oldPath: String? = nil, additions: Int?, deletions: Int?) {
        self.path = path
        self.oldPath = oldPath
        self.additions = additions
        self.deletions = deletions
    }
}

/// Outcome of a trial merge (`git merge-tree --write-tree`), made without touching the work tree.
package struct MergeTreeResult: Codable, Sendable, Hashable {
    /// An informational message of the merge, such as a conflict or an auto-merge note.
    package struct Message: Codable, Sendable, Hashable {
        /// Files the message is about.
        package var paths: [String]
        /// Stable machine-readable kind, for example `CONFLICT (contents)`.
        package var kind: String
        package var text: String

        package init(paths: [String], kind: String, text: String) {
            self.paths = paths
            self.kind = kind
            self.text = text
        }
    }

    /// Object id of the merged tree, `nil` when git printed nothing.
    package var tree: String?
    /// Files the merge cannot resolve, each listed once.
    package var conflictedPaths: [String]
    package var messages: [Message]

    /// True when no file conflicts; git's exit status 0 says the same.
    package var isClean: Bool { conflictedPaths.isEmpty }

    package init(tree: String?, conflictedPaths: [String], messages: [Message] = []) {
        self.tree = tree
        self.conflictedPaths = conflictedPaths
        self.messages = messages
    }
}

/// How far `git worktree remove` may go.
package enum WorktreeRemovalForce: Codable, Sendable, Equatable {
    /// Refuses a worktree with uncommitted changes or a lock.
    case none
    /// Removes a worktree with uncommitted changes (`--force`).
    case dirty
    /// Also removes a locked worktree (`--force --force`).
    case locked
}

/// An entry of `git worktree list --porcelain`.
package struct Worktree: Codable, Sendable, Hashable {
    package var path: URL
    package var head: String?
    /// Short branch name, `nil` when detached.
    package var branch: String?
    package var isBare: Bool
    package var isDetached: Bool
    /// Why the worktree is locked: empty for a bare `locked`, `nil` when it is not locked.
    package var lockReason: String?
    /// Why git may prune the entry, such as a missing folder; `nil` while the entry is valid.
    package var prunableReason: String?

    package var isLocked: Bool { lockReason != nil }
    package var isPrunable: Bool { prunableReason != nil }

    package init(
        path: URL,
        head: String?,
        branch: String?,
        isBare: Bool = false,
        isDetached: Bool = false,
        lockReason: String? = nil,
        prunableReason: String? = nil
    ) {
        self.path = path
        self.head = head
        self.branch = branch
        self.isBare = isBare
        self.isDetached = isDetached
        self.lockReason = lockReason
        self.prunableReason = prunableReason
    }
}

/// One line of a diff hunk.
package struct DiffLine: Codable, Sendable, Hashable {
    package enum Kind: String, Sendable, Hashable, Codable {
        case context
        case added
        case removed
    }

    package var kind: Kind
    package var text: String
    package var oldNumber: Int?
    package var newNumber: Int?
    /// UTF-16 ranges of changed words, filled by word diff.
    package var changedRanges: [Range<Int>]
    /// True for the last line of a side that ends without a line break (git's `\ No newline at end of file`).
    package var endsWithoutLineBreak = false

    package init(
        kind: Kind,
        text: String,
        oldNumber: Int?,
        newNumber: Int?,
        changedRanges: [Range<Int>] = [],
        endsWithoutLineBreak: Bool = false
    ) {
        self.kind = kind
        self.text = text
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.changedRanges = changedRanges
        self.endsWithoutLineBreak = endsWithoutLineBreak
    }
}

/// A contiguous block of changes with its context.
package struct Hunk: Codable, Sendable, Hashable {
    package var oldStart: Int
    package var oldCount: Int
    package var newStart: Int
    package var newCount: Int
    /// Text after the second `@@`, usually the enclosing function.
    package var header: String
    package var lines: [DiffLine]

    package init(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, header: String, lines: [DiffLine]) {
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.header = header
        self.lines = lines
    }
}

/// The diff of one file.
package struct FileDiff: Codable, Sendable, Hashable {
    package var change: FileChange
    package var hunks: [Hunk]
    /// Why the file has no lines to show; `nil` for text.
    package var unreadable: UnreadableText?

    /// True when git or Drakkar found the file binary.
    package var isBinary: Bool { unreadable == .binary }

    package init(change: FileChange, hunks: [Hunk], isBinary: Bool = false) {
        self.init(change: change, hunks: hunks, unreadable: isBinary ? .binary : nil)
    }

    package init(change: FileChange, hunks: [Hunk], unreadable: UnreadableText?) {
        self.change = change
        self.hunks = hunks
        self.unreadable = unreadable
    }
}

extension FileDiff {
    /// The line that says "no newline at end of file": the last line of the side without a final line break
    /// while the other side has one; `nil` when both sides end alike.
    ///
    /// Without it a dropped or added final line break shows as a removed and an added line that read the same.
    package var lineWithoutFinalBreak: DiffLineID? {
        let lines = hunks.last?.lines ?? []
        let old = lines.last { $0.kind != .added && $0.endsWithoutLineBreak }
        let new = lines.last { $0.kind != .removed && $0.endsWithoutLineBreak }
        switch (old, new) {
        case (let old?, nil): return old.oldNumber.map(DiffLineID.old)
        case (nil, let new?): return new.newNumber.map(DiffLineID.new)
        default: return nil
        }
    }
}
