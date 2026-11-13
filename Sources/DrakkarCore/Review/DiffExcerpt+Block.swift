import DrakkarModel
import Foundation

extension DiffExcerpt {
    /// The rows in a fenced block: a `diff` block with `+`, `-` and space markers, or a block of code
    /// tagged with the file's language.
    ///
    /// - Parameters:
    ///   - asDiff: True for a `diff` block; false for the code alone, as in Final or without changes.
    ///   - newFileLines: Lines of the new file, for the code block.
    /// - Returns: The block, fences included, no trailing newline.
    package func block(asDiff: Bool, newFileLines: [String]?) -> String {
        let body: [String]
        let tag: String
        if asDiff {
            tag = "diff"
            body = rows.map { row in
                switch row.kind {
                case .added: "+" + row.text
                case .removed: "-" + row.text
                case .context: " " + row.text
                }
            }
        } else {
            tag = Self.fenceTag(path)
            body = code(newFileLines: newFileLines).components(separatedBy: "\n")
        }
        let fence = Self.fence(for: body)
        return ([fence + tag] + body + [fence]).joined(separator: "\n")
    }

    /// The reference and the rows under it, ⌥⇧⌘C: a `diff` block when the rows have changes and the
    /// view shows them, otherwise the code.
    ///
    /// - Parameters:
    ///   - showsChanges: False in Final, which shows the code as it will be.
    ///   - newFileLines: Lines of the new file.
    ///   - revision: The commit the rows are from, named after the reference; `nil` for the working copy.
    /// - Returns: The reference, a newline and the block.
    package func referenceWithCode(showsChanges: Bool, newFileLines: [String]?, revision: String? = nil) -> String {
        reference(revision: revision) + "\n" + block(asDiff: showsChanges && hasChanges, newFileLines: newFileLines)
    }

    /// Three backticks, or one more than the longest run of backticks anywhere inside.
    ///
    /// Anywhere, not only at the start of a line: a closing fence may be indented up to three
    /// spaces, and in a `diff` block every line starts with its marker.
    private static func fence(for lines: [String]) -> String {
        let longest = lines.flatMap { line in line.split { $0 != "`" }.map(\.count) }.max() ?? 0
        return String(repeating: "`", count: max(3, longest + 1))
    }

    /// The info string of a code block: the language Drakkar colours the file as, else its extension.
    private static func fenceTag(_ path: String) -> String {
        if let language = SyntaxLanguage.forPath(path) { return language.name }
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.allSatisfy { $0.isLetter || $0.isNumber } ? ext : ""
    }
}
