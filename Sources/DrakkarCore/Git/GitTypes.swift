import Foundation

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
package struct StatusSnapshot: Sendable, Hashable {
    /// `nil` when HEAD is detached.
    package var branch: String?
    /// `nil` before the first commit.
    package var head: String?
    package var upstream: String?
    package var ahead: Int
    package var behind: Int
    package var changes: [FileChange]

    package init(
        branch: String?,
        head: String?,
        upstream: String? = nil,
        ahead: Int = 0,
        behind: Int = 0,
        changes: [FileChange] = []
    ) {
        self.branch = branch
        self.head = head
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.changes = changes
    }
}

/// A branch, tag or HEAD pointer shown next to a commit.
package struct Ref: Sendable, Hashable, Codable {
    package enum Kind: String, Sendable, Hashable, Codable {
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

    package init(
        hash: String,
        parents: [String],
        author: String,
        email: String,
        date: Date,
        subject: String,
        refs: [Ref] = []
    ) {
        self.hash = hash
        self.parents = parents
        self.author = author
        self.email = email
        self.date = date
        self.subject = subject
        self.refs = refs
    }
}

/// An entry of `git worktree list --porcelain`.
package struct Worktree: Sendable, Hashable {
    package var path: URL
    package var head: String?
    /// Short branch name, `nil` when detached.
    package var branch: String?
    package var isBare: Bool
    package var isLocked: Bool
    package var isPrunable: Bool

    package init(
        path: URL,
        head: String?,
        branch: String?,
        isBare: Bool = false,
        isLocked: Bool = false,
        isPrunable: Bool = false
    ) {
        self.path = path
        self.head = head
        self.branch = branch
        self.isBare = isBare
        self.isLocked = isLocked
        self.isPrunable = isPrunable
    }
}

/// One line of a diff hunk.
package struct DiffLine: Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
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

    package init(kind: Kind, text: String, oldNumber: Int?, newNumber: Int?, changedRanges: [Range<Int>] = []) {
        self.kind = kind
        self.text = text
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.changedRanges = changedRanges
    }
}

/// A contiguous block of changes with its context.
package struct Hunk: Sendable, Hashable {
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
package struct FileDiff: Sendable, Hashable {
    package var change: FileChange
    package var hunks: [Hunk]
    package var isBinary: Bool

    package init(change: FileChange, hunks: [Hunk], isBinary: Bool = false) {
        self.change = change
        self.hunks = hunks
        self.isBinary = isBinary
    }
}
