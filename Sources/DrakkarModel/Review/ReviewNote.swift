#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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
    /// True for a one-line note on a removed line: ``line`` is then its number in the old file.
    package var isOnRemovedLine: Bool

    package init(
        id: UUID = UUID(),
        path: String,
        line: Int,
        code: String,
        text: String,
        endLine: Int? = nil,
        block: String? = nil,
        isOnRemovedLine: Bool = false
    ) {
        self.id = id
        self.path = path
        self.line = line
        self.code = code
        self.text = text
        self.endLine = endLine
        self.block = block
        self.isOnRemovedLine = isOnRemovedLine
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        path = try container.decode(String.self, forKey: .path)
        line = try container.decode(NumberBounds.line, forKey: .line)
        code = try container.decode(String.self, forKey: .code)
        text = try container.decode(String.self, forKey: .text)
        endLine = try container.decodeIfPresent(line...NumberBounds.line.upperBound, forKey: .endLine)
        block = try container.decodeIfPresent(String.self, forKey: .block)
        // Notes saved before removed lines were told apart are on new lines.
        isOnRemovedLine = try container.decodeIfPresent(Bool.self, forKey: .isOnRemovedLine) ?? false
    }

    /// True for a note on a range of lines.
    package var isRange: Bool {
        endLine != nil
    }
}
