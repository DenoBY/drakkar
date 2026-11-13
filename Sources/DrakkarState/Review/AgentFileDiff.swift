import DrakkarModel
import Foundation

/// The diff Review shows for an agent file: the copy's version against the one it last agreed on with
/// its base, which is what its merge would carry.
///
/// Agent files are outside git, so the hunks come from comparing the two texts here, shaped as
/// `git diff` gives them.
package enum AgentFileDiff {
    /// The diff of `path` from `agreed` to `current` and the current file's lines.
    ///
    /// - Parameters:
    ///   - path: Path relative to the copy.
    ///   - agreed: The version both sides last agreed on; `nil` when the copy added the file.
    ///   - current: The copy's version; `nil` when the copy deleted it.
    ///   - contextLines: Unchanged lines around each change.
    /// - Returns: The diff, without hunks when a side is not text, and the current lines (`nil` when
    ///   they cannot be shown).
    package static func make(path: String, agreed: Data?, current: Data?, contextLines: Int)
        -> (diff: FileDiff, lines: [String]?)
    {
        let kind: FileChangeKind = agreed == nil ? .added : (current == nil ? .deleted : .modified)
        let change = FileChange(path: path, kind: kind)
        let old: [String]
        let new: [String]
        do {
            old = try lines(of: agreed)
            new = try lines(of: current)
        } catch {
            return (FileDiff(change: change, hunks: [], unreadable: error), nil)
        }
        return (FileDiff(change: change, hunks: hunks(old: old, new: new, contextLines: contextLines)), new)
    }

    /// The lines of one version, none when it is absent.
    private static func lines(of data: Data?) throws(UnreadableText) -> [String] {
        guard let data else { return [] }
        return ReviewStore.lines(of: try ReviewStore.text(of: data))
    }

    /// The hunks that turn `old` into `new`, each change with `contextLines` around it; changes closer
    /// than twice that share a hunk.
    package static func hunks(old: [String], new: [String], contextLines: Int) -> [Hunk] {
        var lines: [DiffLine] = []
        var nextOld = 0
        var nextNew = 0
        // A sentinel match past both ends closes the last run of changes.
        for match in LineDiff.matches(old, new) + [(a: old.count, b: new.count)] {
            for index in nextOld..<match.a {
                lines.append(DiffLine(kind: .removed, text: old[index], oldNumber: index + 1, newNumber: nil))
            }
            for index in nextNew..<match.b {
                lines.append(DiffLine(kind: .added, text: new[index], oldNumber: nil, newNumber: index + 1))
            }
            if match.a < old.count {
                lines.append(
                    DiffLine(kind: .context, text: old[match.a], oldNumber: match.a + 1, newNumber: match.b + 1)
                )
            }
            nextOld = match.a + 1
            nextNew = match.b + 1
        }
        let changed = lines.indices.filter { lines[$0].kind != .context }
        guard let first = changed.first else { return [] }
        var spans: [ClosedRange<Int>] = []
        var span = first...first
        for index in changed.dropFirst() {
            if index - span.upperBound <= contextLines * 2 + 1 {
                span = span.lowerBound...index
            } else {
                spans.append(span)
                span = index...index
            }
        }
        spans.append(span)
        return spans.map { span in
            let range = max(0, span.lowerBound - contextLines)...min(lines.count - 1, span.upperBound + contextLines)
            let body = Array(lines[range])
            let before = lines[..<range.lowerBound]
            let oldBefore = before.count(where: { $0.oldNumber != nil })
            let newBefore = before.count(where: { $0.newNumber != nil })
            let oldCount = body.count(where: { $0.oldNumber != nil })
            let newCount = body.count(where: { $0.newNumber != nil })
            // As git: a side with no lines in the hunk starts at the line before it.
            var hunk = Hunk(
                oldStart: oldCount == 0 ? oldBefore : oldBefore + 1,
                oldCount: oldCount,
                newStart: newCount == 0 ? newBefore : newBefore + 1,
                newCount: newCount,
                header: "",
                lines: body
            )
            WordDiff.apply(to: &hunk)
            return hunk
        }
    }
}
