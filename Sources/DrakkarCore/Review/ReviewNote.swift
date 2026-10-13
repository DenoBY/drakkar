import Foundation

/// A note left on a line in Review, sent to the agent as markdown.
package struct ReviewNote: Sendable, Hashable, Codable, Identifiable {
    package var id: UUID
    /// Path relative to the repository root.
    package var path: String
    package var line: Int
    /// The code on that line when the note was written.
    package var code: String
    package var text: String

    package init(id: UUID = UUID(), path: String, line: Int, code: String, text: String) {
        self.id = id
        self.path = path
        self.line = line
        self.code = code
        self.text = text
    }
}
