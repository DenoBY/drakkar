import Foundation

/// A place in an editor buffer: zero-based line and UTF-16 column, as `NSString` counts.
package struct BufferPosition: Sendable, Hashable, Comparable {
    package var line: Int
    package var column: Int

    package init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }

    package static func < (lhs: BufferPosition, rhs: BufferPosition) -> Bool {
        (lhs.line, lhs.column) < (rhs.line, rhs.column)
    }
}

/// A replacement in an editor buffer, in buffer coordinates.
package struct BufferEdit: Sendable, Hashable {
    package var start: BufferPosition
    package var end: BufferPosition
    package var text: String

    package init(start: BufferPosition, end: BufferPosition, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

extension PositionEncoding {
    /// Converts a UTF-16 column of `line` to the server's `character`.
    package func character(ofColumn column: Int, in line: String) -> Int {
        let column = min(max(0, column), line.utf16.count)
        if self == .utf16 {
            return column
        }
        var units = 0
        var walked = 0
        for scalar in line.unicodeScalars {
            walked += scalar.utf16.count
            // A column inside a surrogate pair counts as the start of that character.
            if walked > column { break }
            units += self == .utf8 ? scalar.utf8.count : 1
        }
        return units
    }

    /// Converts the server's `character` on `line` to a UTF-16 column.
    ///
    /// A position inside a character snaps to its start, one past the end of the line to the end.
    package func column(ofCharacter character: Int, in line: String) -> Int {
        guard character > 0 else { return 0 }
        if self == .utf16 {
            return min(character, line.utf16.count)
        }
        var units = 0
        var column = 0
        for scalar in line.unicodeScalars {
            let width = self == .utf8 ? scalar.utf8.count : 1
            if units + width > character { return column }
            units += width
            column += scalar.utf16.count
        }
        return column
    }

    /// Converts a server position to buffer coordinates; a line past the end clamps to the end of the text.
    package func bufferPosition(of position: LSPPosition, in lines: [String]) -> BufferPosition? {
        guard position.line >= 0, let last = lines.indices.last else { return nil }
        if position.line > last {
            return BufferPosition(line: last, column: lines[last].utf16.count)
        }
        return BufferPosition(
            line: position.line,
            column: column(ofCharacter: position.character, in: lines[position.line])
        )
    }

    /// Converts buffer coordinates to a server position.
    package func lspPosition(of position: BufferPosition, in lines: [String]) -> LSPPosition {
        let line = lines.indices.contains(position.line) ? lines[position.line] : ""
        return LSPPosition(line: position.line, character: character(ofColumn: position.column, in: line))
    }
}

/// Line-level difference between two versions of a document, for incremental `didChange`:
/// `new` equals `old` with `old[start..<start+removed]` replaced by `new[start..<start+inserted]`.
package struct LineSplice: Sendable, Hashable {
    package var start: Int
    package var removed: Int
    package var inserted: Int

    /// Finds the lines that differ; works for any edit (typing, paste, undo) without knowing what happened.
    package init(old: [Substring], new: [Substring]) {
        let shared = min(old.count, new.count)
        var start = 0
        while start < shared, old[start] == new[start] { start += 1 }
        var tail = 0
        while tail < shared - start, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        self.start = start
        removed = old.count - start - tail
        inserted = new.count - start - tail
    }

    /// Builds the `didChange` content change from `old` to `new` text.
    ///
    /// Completion sends the text on every keystroke, and a whole file of hundreds of kilobytes
    /// would be re-parsed each time, so only whole changed lines are sent. Texts that do not end
    /// with a newline are sent whole: their last line has no end to put in a range.
    package static func change(from old: String, to new: String, sync: TextDocumentSyncKind)
        -> TextDocumentContentChange
    {
        guard sync == .incremental, old.hasSuffix("\n"), new.hasSuffix("\n") else {
            return TextDocumentContentChange(range: nil, text: new)
        }
        let oldLines = old.dropLast().split(separator: "\n", omittingEmptySubsequences: false)
        let newLines = new.dropLast().split(separator: "\n", omittingEmptySubsequences: false)
        let splice = LineSplice(old: oldLines, new: newLines)
        let text = newLines[splice.start..<(splice.start + splice.inserted)].map { $0 + "\n" }.joined()
        let range = LSPRange(
            start: LSPPosition(line: splice.start, character: 0),
            end: LSPPosition(line: splice.start + splice.removed, character: 0)
        )
        return TextDocumentContentChange(range: range, text: text)
    }
}
