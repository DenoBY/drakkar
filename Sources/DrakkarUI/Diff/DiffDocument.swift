import DrakkarCore

/// How ``DiffView`` lays out a file diff; the review header switches it with `w`, `c` and `f`.
package nonisolated enum DiffMode: Sendable, Hashable, CaseIterable {
    /// Every line of the file with the changes inline.
    case wholeFile
    /// Only the hunks; unchanged code between them is folded.
    case changes
    /// The new file as it will be: no removed lines, markers in the margin.
    case final
}

/// A line of a diff that stays the same across modes and expansions.
///
/// Context and added lines are named by their number in the new file, removed lines by
/// their number in the old one, so notes keep their place when the mode changes.
package nonisolated enum DiffLineID: Sendable, Hashable {
    case old(Int)
    case new(Int)
}

/// What ``DiffView`` shows: a file diff and, when known, the full text of the new file.
///
/// The full text is what folded context, Whole file and Final are made of; without it
/// gaps between hunks stay folded and Final shows only the lines the hunks carry.
package nonisolated struct DiffDocument: Sendable, Hashable {
    package var diff: FileDiff
    /// Lines of the new file without line terminators; empty for a deleted file.
    package var newFileLines: [String]?

    package init(diff: FileDiff, newFileLines: [String]? = nil) {
        self.diff = diff
        self.newFileLines = newFileLines
    }

    /// False for an added file: it has no old line numbers.
    package var hasOldNumbers: Bool { diff.change.kind != .added && diff.change.kind != .untracked }

    /// False for a deleted file: it has no new line numbers.
    package var hasNewNumbers: Bool { diff.change.kind != .deleted }

    /// Returns the text of a line: a new-file line, or a removed line of the old file; `nil` when the
    /// document has no such line.
    package func text(of line: DiffLineID) -> String? {
        let lines = diff.hunks.flatMap(\.lines)
        switch line {
        case .new(let number):
            if let newFileLines {
                return newFileLines.indices.contains(number - 1) ? newFileLines[number - 1] : nil
            }
            return lines.first { $0.newNumber == number }?.text
        case .old(let number):
            return lines.first { $0.kind == .removed && $0.oldNumber == number }?.text
        }
    }

    /// Returns the one line with `text` on one side: removed lines, or the lines of the new file;
    /// `nil` when there is none or several.
    package func onlyLine(withText text: String, removed: Bool) -> DiffLineID? {
        let found: [DiffLineID]
        if removed {
            found = diff.hunks.flatMap(\.lines).filter { $0.kind == .removed && $0.text == text }
                .compactMap { $0.oldNumber.map(DiffLineID.old) }
        } else {
            found = (newFileLines ?? []).enumerated().filter { $0.element == text }.map { .new($0.offset + 1) }
        }
        return found.count == 1 ? found.first : nil
    }

    /// Returns the line closest by number to `line` on its own side (new-file lines, or removed lines),
    /// else on the other side.
    ///
    /// - Parameters:
    ///   - line: Where to look from.
    ///   - excluded: Lines never returned, such as lines with a note.
    /// - Returns: The line, `nil` when the document has no other lines.
    package func nearestLine(to line: DiffLineID, excluding excluded: Set<DiffLineID> = []) -> DiffLineID? {
        let hunkLines = diff.hunks.flatMap(\.lines)
        let newNumbers = newFileLines.map { $0.indices.map { $0 + 1 } } ?? hunkLines.compactMap(\.newNumber)
        let removedNumbers = hunkLines.filter { $0.kind == .removed }.compactMap(\.oldNumber)
        func closest(_ numbers: [Int], to number: Int, as id: (Int) -> DiffLineID) -> DiffLineID? {
            numbers.filter { !excluded.contains(id($0)) }.min { abs($0 - number) < abs($1 - number) }.map(id)
        }
        switch line {
        case .new(let number):
            return closest(newNumbers, to: number, as: DiffLineID.new)
                ?? closest(removedNumbers, to: number, as: DiffLineID.old)
        case .old(let number):
            return closest(removedNumbers, to: number, as: DiffLineID.old)
                ?? closest(newNumbers, to: number, as: DiffLineID.new)
        }
    }

    /// Splits file contents into lines the way git counts them.
    ///
    /// A trailing newline does not start an extra line, and `\r` of CRLF files is dropped
    /// so the lines match the hunk text from `GitParser.unifiedDiff`.
    package static func lines(of text: String) -> [String] {
        // Split on bytes: `\r\n` is one `Character`, so a character split would miss it.
        var lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { line in
            String(Substring(line.last == UInt8(ascii: "\r") ? line.dropLast() : line))
        }
        if lines.last == "" {
            lines.removeLast()
        }
        return lines
    }
}
