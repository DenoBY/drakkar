import Foundation

/// The version of a file the copy is compared with, read once from git.
///
/// The gutter bars come from diffing the buffer against it in memory, so they follow typing
/// without a save or a git run per keystroke.
nonisolated enum ChangeBase: Sendable, Hashable {
    /// Git does not know the file: every line is new and no bars are drawn.
    case untracked
    /// Git ignores the file: there is nothing to compare with, so no count and no bars.
    case ignored
    /// The file at the compared revision; empty when the revision does not hold it.
    case text(lines: [String], against: String)
}

/// Tickets for asynchronous work where only the newest run may publish its result.
struct LatestWins {
    private var newest = 0

    /// Starts a run; every earlier ticket becomes stale.
    mutating func start() -> Int {
        newest += 1
        return newest
    }

    func isNewest(_ ticket: Int) -> Bool {
        ticket == newest
    }
}

/// Lines a buffer added, changed and removed against its ``ChangeBase``.
nonisolated enum LineChanges {
    /// Lines of a text for comparing: the empty piece after a final line feed is not a line,
    /// as git does not count it.
    static func lines(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// Diffs off the main actor: a long file takes a while, and typing must not wait for it.
    ///
    /// A cancelled run stops early with a summary nobody should show.
    @concurrent
    static func computed(_ base: ChangeBase, buffer: String) async -> FileChangeSummary {
        summary(base, buffer: buffer, shouldStop: { Task.isCancelled })
    }

    /// The change summary of `buffer` against `base`, in the shape `git diff -U0` gives it.
    static func summary(
        _ base: ChangeBase,
        buffer: String,
        shouldStop: () -> Bool = { false }
    ) -> FileChangeSummary {
        let new = lines(buffer)
        guard case .text(let old, let against) = base else {
            return FileChangeSummary(additions: new.count, deletions: 0, against: FileChangeSummary.notInGit, lines: [])
        }
        var summary = FileChangeSummary(additions: 0, deletions: 0, against: against, lines: [])
        var nextOld = 0
        var nextNew = 0
        // A sentinel match past both ends closes the last run of changes.
        for match in LineDiff.matches(old, new, shouldStop: shouldStop) + [(a: old.count, b: new.count)] {
            let removed = match.a - nextOld
            let added = match.b - nextNew
            summary.additions += added
            summary.deletions += removed
            if added > 0 {
                summary.lines.append(
                    LineChange(lines: (nextNew + 1)...match.b, kind: removed > 0 ? .changed : .added)
                )
            } else if removed > 0 {
                let below = nextNew + 1
                summary.lines.append(LineChange(lines: below...below, kind: .removed))
            }
            nextOld = match.a + 1
            nextNew = match.b + 1
        }
        return summary
    }
}
