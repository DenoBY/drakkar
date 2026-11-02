import Foundation

/// Why a server's edits were not applied; the text is left as it was.
package enum TextEditFailure: Error, Sendable, Hashable {
    /// A position lies on a line past the end of the text or inside a character, or a range ends
    /// before it starts: the server read another text than this one.
    case outOfBounds(LSPPosition)
    /// Two edits replace the same text.
    case overlapping
}

/// Applies the text edits of a `WorkspaceEdit`.
package enum TextEditApplication {
    /// Replaces the ranges of `edits` in `text`, all of them or none.
    ///
    /// A character past the end of its line stands for the end of the line, as the specification has
    /// it. Nothing else is forgiven: a line past the text or a position inside a character says the
    /// server's copy differs, and writing there would corrupt the file. The one position past the last
    /// line that counts is `{line: lineCount, character: 0}`, the end of the text. Lines end with `\n`,
    /// `\r\n` or `\r`, as the specification counts them.
    ///
    /// - Parameters:
    ///   - edits: The edits, positions in the text as it is; inserts at one place keep their order.
    ///   - text: The document.
    ///   - encoding: How the server counts characters.
    /// - Returns: The changed text.
    /// - Throws: ``TextEditFailure`` when an edit does not fit the text.
    package static func apply(
        _ edits: [LSPTextEdit],
        to text: String,
        encoding: PositionEncoding
    ) throws(TextEditFailure) -> String {
        var units = Array(text.utf16)
        let lines = lineRanges(of: units)
        var spans: [Span] = []
        for (order, edit) in edits.enumerated() {
            let start = try offset(of: edit.range.start, in: units, lines: lines, encoding: encoding)
            let end = try offset(of: edit.range.end, in: units, lines: lines, encoding: encoding)
            guard start <= end else { throw .outOfBounds(edit.range.end) }
            spans.append(Span(range: start..<end, order: order, text: edit.newText))
        }
        spans.sort { ($0.range.lowerBound, $0.order) < ($1.range.lowerBound, $1.order) }
        for (earlier, later) in zip(spans, spans.dropFirst()) where earlier.range.upperBound > later.range.lowerBound {
            throw .overlapping
        }
        // From the bottom up, so the offsets of the edits still to come stay valid.
        for span in spans.reversed() {
            units.replaceSubrange(span.range, with: Array(span.text.utf16))
        }
        return String(decoding: units, as: UTF16.self)
    }

    private struct Span {
        var range: Range<Int>
        var order: Int
        var text: String
    }

    private static func lineRanges(of units: [UTF16.CodeUnit]) -> [Range<Int>] {
        let newline = UTF16.CodeUnit(UInt8(ascii: "\n"))
        let carriageReturn = UTF16.CodeUnit(UInt8(ascii: "\r"))
        var lines: [Range<Int>] = []
        var start = 0
        var index = 0
        while index < units.count {
            let unit = units[index]
            guard unit == newline || unit == carriageReturn else {
                index += 1
                continue
            }
            lines.append(start..<index)
            let isPair = unit == carriageReturn && index + 1 < units.count && units[index + 1] == newline
            index += isPair ? 2 : 1
            start = index
        }
        lines.append(start..<units.count)
        return lines
    }

    private static func offset(
        of position: LSPPosition,
        in units: [UTF16.CodeUnit],
        lines: [Range<Int>],
        encoding: PositionEncoding
    ) throws(TextEditFailure) -> Int {
        if position.line == lines.count, position.character == 0 { return units.count }
        guard lines.indices.contains(position.line), position.character >= 0 else {
            throw .outOfBounds(position)
        }
        let line = lines[position.line]
        var counted = 0
        var offset = line.lowerBound
        for scalar in String(decoding: units[line], as: UTF16.self).unicodeScalars {
            if counted >= position.character { break }
            counted += encoding.width(of: scalar)
            offset += scalar.utf16.count
        }
        guard counted <= position.character else { throw .outOfBounds(position) }
        return offset
    }
}

extension PositionEncoding {
    fileprivate func width(of scalar: Unicode.Scalar) -> Int {
        switch self {
        case .utf8: scalar.utf8.count
        case .utf16: scalar.utf16.count
        case .utf32: 1
        }
    }
}
