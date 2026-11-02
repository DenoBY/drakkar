import Foundation

/// What a save changes in a text by itself: spaces at the ends of lines and the final line break.
package struct TextCleanup: Sendable, Hashable {
    /// One change, in UTF-16 units of ``base``.
    package struct Edit: Sendable, Hashable {
        package var range: NSRange
        package var text: String
    }

    /// The text the edits apply to.
    package let base: String
    /// The changes in order, none overlapping.
    package let edits: [Edit]
    /// The text after the edits.
    package let text: String

    /// Finds what a save changes; `nil` when the text needs nothing.
    ///
    /// The lines under the caret and the selection keep their spaces, as they may be being typed.
    /// A text that is empty once cleaned gets no line break.
    ///
    /// - Parameters:
    ///   - base: The text, line feeds only.
    ///   - trimsTrailingWhitespace: Whether spaces and tabs go from the ends of lines.
    ///   - endsWithLineBreak: Whether a last line with something on it gets a line break.
    ///   - caret: The caret or the start of the selection.
    ///   - selectionLength: The length of the selection in UTF-16 units.
    package init?(
        of base: String,
        trimsTrailingWhitespace: Bool,
        endsWithLineBreak: Bool,
        caret: BufferPosition,
        selectionLength: Int
    ) {
        var edits: [Edit] = []
        var line = 0
        var lineStart = 0
        var offset = 0
        var selectionEnd = -1
        var spaces: Int?
        func isKept(_ line: Int, startingAt start: Int) -> Bool {
            line == caret.line || (line > caret.line && start <= selectionEnd)
        }
        func closeLine() {
            if line == caret.line { selectionEnd = lineStart + caret.column + selectionLength }
            if trimsTrailingWhitespace, let start = spaces, !isKept(line, startingAt: lineStart) {
                edits.append(Edit(range: NSRange(location: start, length: offset - start), text: ""))
            }
        }
        for unit in base.utf16 {
            switch unit {
            case 0x20, 0x09:
                if spaces == nil { spaces = offset }
            case 0x0A:
                closeLine()
                spaces = nil
                line += 1
                lineStart = offset + 1
            default:
                spaces = nil
            }
            offset += 1
        }
        closeLine()
        let removedAtEnd = edits.last.map { NSMaxRange($0.range) == offset ? $0.range.length : 0 } ?? 0
        if endsWithLineBreak, offset - lineStart - removedAtEnd > 0 {
            edits.append(Edit(range: NSRange(location: offset, length: 0), text: "\n"))
        }
        guard !edits.isEmpty else { return nil }
        let cleaned = NSMutableString(string: base)
        for edit in edits.reversed() { cleaned.replaceCharacters(in: edit.range, with: edit.text) }
        self.base = base
        self.edits = edits
        text = cleaned as String
    }

    /// Returns where a selection stands after the edits: text inserted right at it stays after it.
    package func moved(_ selection: NSRange) -> NSRange {
        let start = moved(selection.location)
        return NSRange(location: start, length: moved(NSMaxRange(selection)) - start)
    }

    private func moved(_ offset: Int) -> Int {
        var shift = 0
        for edit in edits {
            if edit.range.location >= offset { break }
            shift += edit.text.utf16.count - min(edit.range.length, offset - edit.range.location)
        }
        return offset + shift
    }
}
