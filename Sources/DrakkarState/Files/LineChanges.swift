import DrakkarModel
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
    case absent(against: String)
    /// The file at the compared revision.
    ///
    /// `endsWithLineBreak` tells whether the file's last line has a line break after it, which
    /// ``LineChanges/lines(_:)`` leaves out.
    case text(lines: [String], against: String, endsWithLineBreak: Bool = true)

    /// The base of a file at the compared revision, read as `text`.
    static func text(_ text: String, against: String) -> ChangeBase {
        .text(lines: LineChanges.lines(text), against: against, endsWithLineBreak: text.hasSuffix("\n"))
    }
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
        let old: [String]
        let against: String
        let oldEndsWithBreak: Bool
        switch base {
        case .untracked, .ignored:
            return FileChangeSummary(additions: new.count, deletions: 0, against: FileChangeSummary.notInGit, lines: [])
        case .absent(let revision):
            return FileChangeSummary(additions: new.count, deletions: 0, against: revision, lines: [])
        case .text(let lines, let revision, let endsWithLineBreak):
            (old, against, oldEndsWithBreak) = (lines, revision, endsWithLineBreak)
        }
        var summary = FileChangeSummary(additions: 0, deletions: 0, against: against, lines: [])
        var nextOld = 0
        var nextNew = 0
        let matches = LineDiff.matches(old, new, shouldStop: shouldStop)
        // A sentinel match past both ends closes the last run of changes.
        for match in matches + [(a: old.count, b: new.count)] {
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
        guard !old.isEmpty, !new.isEmpty, oldEndsWithBreak != buffer.hasSuffix("\n") else { return summary }
        let lastMatches = matches.last.map { $0.a == old.count - 1 && $0.b == new.count - 1 } ?? false
        finalLineBreak(added: !oldEndsWithBreak, lastLineMatches: lastMatches, lineCount: new.count, in: &summary)
        return summary
    }

    /// Counts a final line break dropped or added as the empty line after it: the
    /// last line itself is not changed by it.
    ///
    /// Dropped, the empty line is removed below the last line; added, it is a new empty line after
    /// it, the one the editor shows past the final line break. When the end of the file changed
    /// anyway, its last run takes the empty line in.
    private static func finalLineBreak(
        added: Bool,
        lastLineMatches: Bool,
        lineCount: Int,
        in summary: inout FileChangeSummary
    ) {
        let after = lineCount + 1
        if added { summary.additions += 1 } else { summary.deletions += 1 }
        guard !lastLineMatches, let index = summary.lines.indices.last else {
            summary.lines.append(LineChange(lines: after...after, kind: added ? .added : .removed))
            return
        }
        // The last line is not matched, so the last run reaches the end: it covers the last line, or
        // removes the old file's tail below it.
        var last = summary.lines[index]
        switch (last.kind, added) {
        case (.removed, true): last = LineChange(lines: after...after, kind: .changed)
        case (.removed, false): break
        case (_, true): last.lines = last.lines.lowerBound...after
        case (_, false): last.kind = .changed
        }
        summary.lines[index] = last
    }
}
