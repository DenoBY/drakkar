import Foundation

/// A note left on a line or a range of lines in Review, sent to the agent as markdown.
package struct ReviewNote: Sendable, Hashable, Codable, Identifiable {
    package var id: UUID
    /// Path relative to the repository root.
    package var path: String
    /// The line, or the first line of a range in the new file.
    package var line: Int
    /// The code on that line when the note was written; empty for a range.
    package var code: String
    package var text: String
    /// Last new-file line of a note on a range, `nil` for a one-line note.
    package var endLine: Int?
    /// The rows of a range note as a fenced block (``DiffExcerpt/block(asDiff:newFileLines:)``).
    package var block: String?

    package init(
        id: UUID = UUID(),
        path: String,
        line: Int,
        code: String,
        text: String,
        endLine: Int? = nil,
        block: String? = nil
    ) {
        self.id = id
        self.path = path
        self.line = line
        self.code = code
        self.text = text
        self.endLine = endLine
        self.block = block
    }

    /// True for a note on a range of lines.
    package var isRange: Bool {
        endLine != nil
    }
}
