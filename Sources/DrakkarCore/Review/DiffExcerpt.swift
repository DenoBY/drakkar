import Foundation

/// Rows picked in a diff and the text they go out as: a reference, the code, a fenced block.
///
/// Numbers are lines of the new file, as Claude Code reads `@path#L47-49` and as familiar copied
/// them; a removed row counts as the new-file line it was cut before.
package struct DiffExcerpt: Sendable, Hashable, Codable {
    /// A picked row.
    package struct Row: Sendable, Hashable, Codable {
        package var kind: DiffLine.Kind
        package var text: String
        /// The new-file line the row stands for: its own number, or for a removed row the line it was cut before.
        package var line: Int

        package init(kind: DiffLine.Kind, text: String, line: Int) {
            self.kind = kind
            self.text = text
            self.line = line
        }
    }

    /// Path from the repository root.
    package var path: String
    /// Rows top to bottom.
    package var rows: [Row]

    package init(path: String, rows: [Row]) {
        self.path = path
        self.rows = rows
    }

    /// First and last new-file line the rows stand for, `nil` without rows.
    package var lines: ClosedRange<Int>? {
        guard let first = rows.map(\.line).min(), let last = rows.map(\.line).max() else { return nil }
        return first...last
    }

    /// `L47` or `L47-49`, empty without rows.
    package var label: String {
        guard let lines else { return "" }
        return Self.label(lines)
    }

    /// `@daemon/conn.py#L47-49`, the @-mention Claude Code reads.
    package var reference: String {
        let label = label
        return label.isEmpty ? "@\(path)" : "@\(path)#\(label)"
    }

    /// True when a row is added or removed.
    package var hasChanges: Bool {
        rows.contains { $0.kind != .context }
    }

    /// `L47` for one line, `L47-49` for a range.
    package static func label(_ lines: ClosedRange<Int>) -> String {
        lines.count == 1 ? "L\(lines.lowerBound)" : "L\(lines.lowerBound)-\(lines.upperBound)"
    }

    /// The code as it reads in the new file, for pasting anywhere.
    ///
    /// The new file's lines from the first to the last picked row in it, lines folded away in between
    /// included; without the full text, the picked rows of the new file. Picked removed rows alone give
    /// their own text, the only code they have.
    ///
    /// - Parameter newFileLines: Lines of the new file, `nil` when unknown.
    /// - Returns: Lines joined with newlines, no trailing newline.
    package func code(newFileLines: [String]?) -> String {
        let kept = rows.filter { $0.kind != .removed }
        guard let first = kept.first?.line, let last = kept.last?.line else {
            return rows.map(\.text).joined(separator: "\n")
        }
        if let newFileLines, first >= 1, last <= newFileLines.count, first <= last {
            return newFileLines[(first - 1)...(last - 1)].joined(separator: "\n")
        }
        return kept.map(\.text).joined(separator: "\n")
    }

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
    /// - Returns: The reference, a newline and the block.
    package func referenceWithCode(showsChanges: Bool, newFileLines: [String]?) -> String {
        reference + "\n" + block(asDiff: showsChanges && hasChanges, newFileLines: newFileLines)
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

extension Hunk {
    /// For each removed line, by its number in the old file, the new-file line it was cut before.
    ///
    /// The line after the cut: the first added line of a replacement, the next unchanged line of a
    /// removal, or one past the last line when the cut ends the file.
    package var cutAnchors: [Int: Int] {
        var anchors: [Int: Int] = [:]
        var next = newCount > 0 ? newStart : newStart + 1
        for line in lines {
            if let number = line.newNumber {
                next = number + 1
            } else if line.kind == .removed, let old = line.oldNumber {
                anchors[old] = next
            }
        }
        return anchors
    }
}

extension FileDiff {
    /// For each removed line of the file, by its old number, the new-file line it was cut before.
    package var cutAnchors: [Int: Int] {
        hunks.reduce(into: [:]) { result, hunk in result.merge(hunk.cutAnchors) { first, _ in first } }
    }
}
