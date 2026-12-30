#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A note on a line or a range, with the row of the diff it shows under.
package struct LineNote: Sendable, Hashable, Identifiable, Codable {
    package var note: ReviewNote
    /// True when the note shows under a removed line: `rowLine` is then its number in the old file
    /// (and so is `note.line` of a one-line note).
    package var onRemovedLine: Bool
    /// The line the note shows under: `note.line` for a one-line note, the last picked row of a range.
    package var rowLine: Int
    /// The picked rows of a note on a range as they were written on, to find its code again after the
    /// file changes; `nil` for a one-line note.
    package var rows: [DiffExcerpt.Row]?
    /// True when the code the note was written on is no longer in its file
    /// (``DiffDocument/anchor(_:)``): it stays under its last row until the code comes back.
    package var isOutdated: Bool

    package var id: UUID { note.id }

    /// Creates a note shown under `rowLine`, by default its own line.
    package init(note: ReviewNote, onRemovedLine: Bool, rowLine: Int? = nil, rows: [DiffExcerpt.Row]? = nil) {
        self.note = note
        self.onRemovedLine = onRemovedLine
        self.rowLine = rowLine ?? note.line
        self.rows = rows
        isOutdated = false
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        note = try container.decode(ReviewNote.self, forKey: .note)
        onRemovedLine = try container.decode(Bool.self, forKey: .onRemovedLine)
        rowLine = try container.decode(NumberBounds.line, forKey: .rowLine)
        // Only a help to find the code again: rows that cannot be read leave the note where it is.
        rows = try? container.decodeIfPresent([DiffExcerpt.Row].self, forKey: .rows)
        isOutdated = try container.decodeIfPresent(Bool.self, forKey: .isOutdated) ?? false
    }

    /// The diff line the note shows under.
    package var rowID: DiffLineID {
        onRemovedLine ? .old(rowLine) : .new(rowLine)
    }

    /// What an outdated note says of its code: `line changed`, or `lines changed` for a range.
    package var changeWording: String {
        note.endLine == nil ? "line changed" : "lines changed"
    }

    /// The code the note was written on, a line per row with the number it had then, the indent the
    /// lines share taken off; empty when no code was kept (a note on an empty line).
    package var writtenCode: [QuotedLine] {
        let lines: [QuotedLine]
        if note.isRange {
            lines = (DiffDocument.pickedRows(of: self) ?? []).map { row in
                // A removed row of a range stands for the line after its cut, not a line of its own.
                QuotedLine(number: row.kind == .removed ? nil : row.line, text: row.text)
            }
        } else {
            lines = note.code.isEmpty ? [] : [QuotedLine(number: note.line, text: note.code)]
        }
        let indent =
            lines.filter { !$0.text.allSatisfy(\.isWhitespace) }
            .map { $0.text.prefix { $0 == " " || $0 == "\t" }.count }.min() ?? 0
        return lines.map { QuotedLine(number: $0.number, text: String($0.text.dropFirst(indent))) }
    }

    /// A line of the code a note was written on, as an outdated note quotes it.
    package struct QuotedLine: Sendable, Hashable {
        /// Its number when the note was written; `nil` for a removed row of a range.
        package var number: Int?
        package var text: String

        package init(number: Int?, text: String) {
            self.number = number
            self.text = text
        }
    }
}
