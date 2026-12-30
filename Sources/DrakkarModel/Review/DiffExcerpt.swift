#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Rows picked in a diff and the text they go out as: a reference, the code, a fenced block.
///
/// Numbers are lines of the new file, as Claude Code reads `@path#L47-49`; a removed row counts as
/// the new-file line it was cut before.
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

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            kind = try container.decode(DiffLine.Kind.self, forKey: .kind)
            text = try container.decode(String.self, forKey: .text)
            line = try container.decode(NumberBounds.line, forKey: .line)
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

    /// The reference of rows of the file in a commit, which names it: `@daemon/conn.py#L47-49 (a41c9e2)`; the plain
    /// ``reference`` without one.
    package func reference(revision: String?) -> String {
        revision.map { "\(reference) (\($0))" } ?? reference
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
