import Foundation

/// One block of changes of a file diff, the unit Review rolls back.
///
/// A run of removed lines and the added lines that took their place, between unchanged lines.
package struct ChangeBlock: Sendable, Hashable {
    /// Zero-based indices of the old file's lines the block removed; for a pure insertion, an empty
    /// range at the place the new lines went in.
    package var old: Range<Int>
    /// Zero-based indices of the new file's lines the block added; for a pure deletion, an empty range
    /// at the place the old lines were cut.
    package var new: Range<Int>

    package init(old: Range<Int>, new: Range<Int>) {
        self.old = old
        self.new = new
    }
}

extension [ChangeBlock] {
    /// Returns the block of these, a file's ``FileDiff/changeBlocks``, that a changed line belongs to.
    ///
    /// - Parameters:
    ///   - kind: The line's kind: a removed line is found by its old number, an added one by its new.
    ///   - oldNumber: One-based number in the old file.
    ///   - newNumber: One-based number in the new file.
    /// - Returns: The block, `nil` for a context line or a number outside every block.
    package func block(of kind: DiffLine.Kind, oldNumber: Int?, newNumber: Int?) -> ChangeBlock? {
        switch kind {
        case .context:
            return nil
        case .removed:
            guard let oldNumber else { return nil }
            return first { $0.old.contains(oldNumber - 1) }
        case .added:
            guard let newNumber else { return nil }
            return first { $0.new.contains(newNumber - 1) }
        }
    }
}

extension Hunk {
    /// The blocks of changes inside the hunk, top to bottom.
    package var changeBlocks: [ChangeBlock] {
        // Git names the line before the hunk when a side is empty, the first line of the hunk otherwise.
        var oldIndex = oldCount == 0 ? oldStart : oldStart - 1
        var newIndex = newCount == 0 ? newStart : newStart - 1
        var blocks: [ChangeBlock] = []
        var index = 0
        while index < lines.count {
            guard lines[index].kind != .context else {
                oldIndex += 1
                newIndex += 1
                index += 1
                continue
            }
            var removed = 0
            var added = 0
            while index < lines.count, lines[index].kind != .context {
                if lines[index].kind == .removed { removed += 1 } else { added += 1 }
                index += 1
            }
            blocks.append(ChangeBlock(old: oldIndex..<oldIndex + removed, new: newIndex..<newIndex + added))
            oldIndex += removed
            newIndex += added
        }
        return blocks
    }
}

extension FileDiff {
    /// The blocks of changes of the file, top to bottom.
    package var changeBlocks: [ChangeBlock] {
        hunks.flatMap(\.changeBlocks)
    }

    /// Returns the block a changed line belongs to, `nil` for an unchanged line.
    ///
    /// - Parameters:
    ///   - kind: The line's kind: a removed line is found by its old number, an added one by its new.
    ///   - oldNumber: One-based number in the old file.
    ///   - newNumber: One-based number in the new file.
    /// - Returns: The block, `nil` for a context line or a number outside every block.
    package func changeBlock(of kind: DiffLine.Kind, oldNumber: Int?, newNumber: Int?) -> ChangeBlock? {
        changeBlocks.block(of: kind, oldNumber: oldNumber, newNumber: newNumber)
    }

    /// The unchanged and removed lines of the hunks by zero-based index in the old file: what the old
    /// side must still hold for blocks of this diff to go back to it.
    package var oldSideLines: [Int: String] {
        var lines: [Int: String] = [:]
        for line in hunks.flatMap(\.lines) where line.kind != .added {
            if let number = line.oldNumber { lines[number - 1] = line.text }
        }
        return lines
    }

    /// True when every unchanged and added line of the hunks is the same line of `newFileLines`: the
    /// diff and the file text were read from the same state of the file.
    package func matches(newFileLines: [String]) -> Bool {
        hunks.allSatisfy { hunk in
            hunk.lines.allSatisfy { line in
                guard let number = line.newNumber else { return true }
                return newFileLines.indices.contains(number - 1) && newFileLines[number - 1] == line.text
            }
        }
    }
}

/// Rolls blocks of changes of a file back to the old text, keeping every other change, as familiar's
/// `revert_op` (`modules/vcs/diff.py`).
package enum BlockRollback {
    /// Splits file contents into lines as git counts them: no extra line after a final newline, no `\r`.
    package static func lines(of text: String) -> [String] {
        // Split on bytes: `\r\n` is one `Character`, so a character split would miss it.
        var lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { line in
            String(Substring(line.last == UInt8(ascii: "\r") ? line.dropLast() : line))
        }
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// True when the old file is still the one the blocks were cut from: every block lies inside both
    /// files, and the old lines hold `expected`, the lines of ``FileDiff/oldSideLines``.
    ///
    /// - Parameters:
    ///   - blocks: Blocks of the diff from `old` to `new`.
    ///   - old: Lines of the old file, from ``lines(of:)``.
    ///   - newCount: Number of lines of the new file.
    ///   - expected: Old lines the diff showed, by zero-based index.
    /// - Returns: False when a block reaches past either file or an old line is not what the diff showed.
    package static func fits(_ blocks: [ChangeBlock], old: [String], newCount: Int, expected: [Int: String]) -> Bool {
        let inside = blocks.allSatisfy { $0.old.upperBound <= old.count && $0.new.upperBound <= newCount }
        return inside && expected.allSatisfy { old.indices.contains($0.key) && old[$0.key] == $0.value }
    }

    /// Returns the new file with `blocks` put back to the old lines they replaced.
    ///
    /// Works on bytes, so line endings and text in any ASCII-compatible encoding stay as they are. An old
    /// last line without a newline that lands mid-file gets the file's line ending.
    /// - Parameters:
    ///   - blocks: Blocks of the diff from `old` to `new`, in any order.
    ///   - old: The file the diff starts from.
    ///   - new: The file the diff ends with.
    /// - Returns: The contents to write.
    package static func revert(_ blocks: [ChangeBlock], old: Data, new: Data) -> Data {
        let oldLines = splitKeepingEnds(old)
        var lines = splitKeepingEnds(new)
        // From the bottom up, so the new-file ranges of the blocks above stay valid.
        for block in blocks.sorted(by: { $0.new.lowerBound > $1.new.lowerBound }) {
            let newRange = block.new.clamped(to: lines.indices)
            let oldRange = block.old.clamped(to: oldLines.indices)
            lines.replaceSubrange(newRange, with: oldLines[oldRange])
        }
        return join(lines)
    }

    /// The lines of `data`, each with its `\n` or `\r\n`; the last one without when the file has none.
    private static func splitKeepingEnds(_ data: Data) -> [Data] {
        var lines: [Data] = []
        var start = data.startIndex
        for index in data.indices where data[index] == UInt8(ascii: "\n") {
            lines.append(data[start...index])
            start = index + 1
        }
        if start < data.endIndex { lines.append(data[start...]) }
        return lines
    }

    /// Joins lines, ending each but the last that has no newline: in the middle of the text it would
    /// run into the next line.
    private static func join(_ lines: [Data]) -> Data {
        let crlf = Data("\r\n".utf8)
        let ending = lines.first { $0.last == UInt8(ascii: "\n") }.map { $0.suffix(2) == crlf ? crlf : Data("\n".utf8) }
        var result = Data()
        for (index, line) in lines.enumerated() {
            result.append(line)
            if index < lines.count - 1, line.last != UInt8(ascii: "\n") {
                result.append(ending ?? Data("\n".utf8))
            }
        }
        return result
    }
}
