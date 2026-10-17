import Foundation

/// Review notes as the markdown sent to the agent.
package enum ReviewMarkdown {
    /// First line of the markdown when the caller gives none.
    package static let defaultTitle = "# Review comments"

    /// Renders notes grouped by file, files and lines sorted.
    ///
    /// ```
    /// # Review comments
    ///
    /// ## Sources/App.swift
    /// - **L42** `let x = 1`
    ///   Why not a constant?
    /// ```
    ///
    /// A note on a range starts `- **L47-49**` and quotes its rows in a fenced block before the text; a
    /// note on a removed line starts `- **L42 (removed, old file)**`.
    ///
    /// - Parameters:
    ///   - notes: Notes to render; the order does not matter.
    ///   - title: First line, which tells what was reviewed.
    /// - Returns: The markdown, or `nil` when there are no notes.
    package static func render(_ notes: [ReviewNote], title: String = defaultTitle) -> String? {
        guard !notes.isEmpty else { return nil }
        let byPath = Dictionary(grouping: notes, by: \.path)
        // Byte order of UTF-8 is code point order, the order familiar sorted paths in.
        let paths = byPath.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var lines = [title, ""]
        for path in paths {
            lines.append("## \(path)")
            // Notes on the same line keep the order they were written in.
            let sorted = (byPath[path] ?? []).enumerated().sorted {
                ($0.element.line, $0.offset) < ($1.element.line, $1.offset)
            }
            for note in sorted.map(\.element) {
                if let endLine = note.endLine {
                    lines.append("- **\(DiffExcerpt.label(note.line...max(note.line, endLine)))**")
                    lines += indented(note.block ?? "")
                } else {
                    let code = note.code.trimmingCharacters(in: .whitespacesAndNewlines)
                    // A removed line is numbered in the old file, which the agent no longer has open.
                    let label = note.isOnRemovedLine ? "L\(note.line) (removed, old file)" : "L\(note.line)"
                    lines.append(code.isEmpty ? "- **\(label)**" : "- **\(label)** \(inlineCode(code))")
                }
                lines += indented(note.text)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// The lines of `text` as the body of a list item; empty lines stay empty.
    private static func indented(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.components(separatedBy: "\n").map { $0.isEmpty ? "" : "  \($0)" }
    }

    /// `code` in backticks; a fence longer than any run of backticks inside keeps it intact.
    private static func inlineCode(_ code: String) -> String {
        var longest = 0
        var run = 0
        for character in code {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        guard longest > 0 else { return "`\(code)`" }
        let fence = String(repeating: "`", count: longest + 1)
        return "\(fence) \(code) \(fence)"
    }
}
