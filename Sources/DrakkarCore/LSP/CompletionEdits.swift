import Foundation

/// The edit an accepted completion item makes on the caret line.
package struct CompletionInsertion: Sendable, Hashable {
    /// UTF-16 column where the replaced text starts.
    package var start: Int
    /// UTF-16 column where the replaced text ends.
    package var end: Int
    /// Text to insert, snippet already expanded.
    package var text: String
    /// Snippet tab stops, offsets in `text`.
    package var stops: [Snippet.TabStop]

    /// Places of the tab stops once `text` is inserted at `base`; a stop spanning lines
    /// collapses to its start, since a selection cannot cross lines there.
    package func tabStopPlaces(insertedAt base: BufferPosition) -> [BufferSpan] {
        stops.map { stop in
            let start = Self.position(base, text, offset: stop.range.lowerBound)
            let end = Self.position(base, text, offset: stop.range.upperBound)
            let columns = end.line == start.line ? start.column..<end.column : start.column..<start.column
            return BufferSpan(line: start.line, columns: columns)
        }
    }

    /// Where the caret goes after insertion at `base` when there are no tab stops.
    package func caretAfterInsertion(at base: BufferPosition) -> BufferPosition {
        Self.position(base, text, offset: text.utf16.count)
    }

    /// Buffer position of UTF-16 `offset` inside `text` inserted at `base`.
    static func position(_ base: BufferPosition, _ text: String, offset: Int) -> BufferPosition {
        let head = (text as NSString).substring(to: min(offset, text.utf16.count))
        let newlines = head.utf16.count { $0 == 0x0A }
        guard newlines > 0 else { return BufferPosition(line: base.line, column: base.column + offset) }
        let lastNewline = (head as NSString).range(of: "\n", options: .backwards).location
        return BufferPosition(line: base.line + newlines, column: offset - lastNewline - 1)
    }
}

/// A buffer line with the caret column on it.
package struct CaretLine: Sendable, Hashable {
    package var text: String
    /// UTF-16 column of the caret.
    package var caret: Int

    package init(text: String, caret: Int) {
        self.text = text
        self.caret = caret
    }
}

/// A column range on one buffer line.
package struct BufferSpan: Sendable, Hashable {
    package var line: Int
    package var columns: Range<Int>

    package init(line: Int, columns: Range<Int>) {
        self.line = line
        self.columns = columns
    }
}

extension CompletionItem {
    /// UTF-16 column from which the item replaces text: the text between it and the caret is the
    /// word the list is filtered by.
    ///
    /// It comes from the item's edit range, not a word regex: intelephense includes `$` in it and
    /// typescript the dot.
    package func startColumn(in line: String, caret: Int, encoding: PositionEncoding) -> Int {
        guard let textEdit else { return BufferWords.wordStart(in: line, caret: caret) }
        return min(encoding.column(ofCharacter: textEdit.insert.start.character, in: line), caret)
    }

    /// Computes the caret-line edit for accepting the item.
    ///
    /// The server computed its range on the text at request time; whatever was typed since lies
    /// between the start and the caret and is replaced with the word. The text after the caret
    /// (the replace range) is overwritten only when the insertion ends with exactly that text,
    /// otherwise someone else's code would be eaten.
    ///
    /// - Parameters:
    ///   - current: The caret line and column now.
    ///   - asked: The caret line and column when completion was requested.
    ///   - encoding: The server's position encoding.
    ///   - indentUnit: One level of indentation in this file (`"    "` or `"\t"`).
    /// - Returns: The replaced columns, the text and its tab stops.
    package func insertion(
        current: CaretLine,
        asked: CaretLine,
        encoding: PositionEncoding,
        indentUnit: String
    ) -> CompletionInsertion {
        let line = current.text
        let caret = current.caret
        let nsLine = line as NSString
        let start = startColumn(in: line, caret: caret, encoding: encoding)
        var end = caret
        if let replace = textEdit?.replace {
            let tail = encoding.column(ofCharacter: replace.end.character, in: asked.text) - asked.caret
            if tail > 0 {
                let available = min(tail, nsLine.length - caret)
                let after = nsLine.substring(with: NSRange(location: caret, length: max(0, available)))
                if newText.hasSuffix(after) {
                    end = min(nsLine.length, caret + tail)
                }
            }
        }
        var source = newText
        if source.contains("\n"), !keepsIndentation {
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            source = Self.reindent(source, indent: indent, unit: indentUnit)
        }
        let snippet = isSnippet ? Snippet(parsing: source) : Snippet(text: source, stops: [])
        let trimmed = Self.droppingCallParentheses(snippet, before: nsLine.substring(from: min(end, nsLine.length)))
        return CompletionInsertion(start: start, end: end, text: trimmed.text, stops: trimmed.stops)
    }

    /// Converts the item's additional edits (auto-import) to buffer coordinates.
    ///
    /// The spec forbids edits overlapping the main one; those are dropped rather than repaired.
    ///
    /// - Parameters:
    ///   - lines: The buffer lines.
    ///   - encoding: The server's position encoding.
    ///   - mainLine: The caret line of the main edit.
    ///   - mainColumns: The columns the main edit replaces.
    /// - Returns: The edits in buffer coordinates, unusable ones left out.
    package func additionalBufferEdits(
        lines: [String],
        encoding: PositionEncoding,
        mainLine: Int,
        mainColumns: Range<Int>
    ) -> [BufferEdit] {
        let mainStart = BufferPosition(line: mainLine, column: mainColumns.lowerBound)
        let mainEnd = BufferPosition(line: mainLine, column: mainColumns.upperBound)
        return additionalTextEdits.compactMap { edit in
            guard let start = encoding.bufferPosition(of: edit.range.start, in: lines),
                let end = encoding.bufferPosition(of: edit.range.end, in: lines), start <= end
            else { return nil }
            let overlaps = start < mainEnd && end > mainStart
            if overlaps || (start == end && start == mainStart) { return nil }
            return BufferEdit(start: start, end: end, text: edit.newText)
        }
    }

    /// Re-indents a multi-line insertion under the line's indentation; leading tabs of its lines
    /// become the file's indentation unit.
    static func reindent(_ text: String, indent: String, unit: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let rest = lines.dropFirst().map { line in
            let body = line.drop { $0 == "\t" }
            return indent + String(repeating: unit, count: line.count - body.count) + body
        }
        return ([String(lines[0])] + rest).joined(separator: "\n")
    }

    /// Drops the item's `()` when the call parentheses already follow the caret:
    /// `is_dir()('/p')` (bmewburn/vscode-intelephense#606).
    static func droppingCallParentheses(_ snippet: Snippet, before after: String) -> Snippet {
        guard after.hasPrefix("("), snippet.text.hasSuffix("()") else { return snippet }
        let cut = snippet.text.utf16.count - 2
        let text = (snippet.text as NSString).substring(to: cut)
        let stops = snippet.stops.filter { $0.range.upperBound <= cut }
        return Snippet(text: text, stops: stops)
    }
}

extension BufferEdit {
    /// Returns where `position` of the original text ends up after `edits` that lie before it.
    ///
    /// Edits above shift it by the lines they add; an edit on the same line to its left shifts the
    /// column too. Edits are applied nearest first, so farther ones keep their coordinates.
    package static func shift(_ position: BufferPosition, through edits: [BufferEdit]) -> BufferPosition {
        var line = position.line
        var column = position.column
        for edit in edits.sorted(by: { ($0.start, $0.end) > ($1.start, $1.end) }) {
            if edit.end > BufferPosition(line: line, column: column) { continue }
            let added = edit.text.utf16.count { $0 == 0x0A }
            if edit.end.line == line {
                let lastLineLength =
                    added > 0
                    ? edit.text.utf16.count - (edit.text as NSString).range(of: "\n", options: .backwards).location - 1
                    : edit.start.column + edit.text.utf16.count
                column = lastLineLength + (column - edit.end.column)
            }
            line += added - (edit.end.line - edit.start.line)
        }
        return BufferPosition(line: line, column: column)
    }
}
