#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One hunk of the diff an agent records for an edit, as Claude Code's `structuredPatch` spells it.
struct PatchHunk: Sendable, Decodable {
    var oldStart: Int
    var oldLines: Int
    var newStart: Int
    var newLines: Int
    var lines: [String]
}

/// An edit's diff as hunks with line numbers, cut to the limits of tool output; counters cover the whole patch.
package struct EditPatch: Sendable {
    package internal(set) var hunks: [Hunk] = []
    package internal(set) var additions = 0
    package internal(set) var deletions = 0

    /// The diff of a new file: all of `content` added, its lines cut to the limits of tool output.
    init(created content: String) {
        let lineCount = Self.lineCount(of: content)
        let kept = Self.lines(of: String(content.prefix(ToolOutput.maxCharacters))).prefix(ToolOutput.maxLines)
        let hunk = PatchHunk(
            oldStart: 0,
            oldLines: 0,
            newStart: 1,
            newLines: lineCount,
            lines: kept.map { "+" + $0 }
        )
        self.init(lineCount == 0 ? [] : [hunk])
        additions = lineCount
    }

    /// Lines of a file's content; a trailing newline ends the last line rather than starting another.
    static func lines(of content: String) -> [String] {
        // Split on bytes: `\r\n` is one `Character`, so a character split would miss it.
        var lines = content.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { line in
            String(Substring(line.last == UInt8(ascii: "\r") ? line.dropLast() : line))
        }
        if lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    /// How many lines ``lines(of:)`` finds in `content`, without making them.
    static func lineCount(of content: String) -> Int {
        let newlines = content.utf8.count { $0 == UInt8(ascii: "\n") }
        return content.utf8.last == UInt8(ascii: "\n") || content.isEmpty ? newlines : newlines + 1
    }

    init(_ patch: [PatchHunk]) {
        var kept = 0
        for raw in patch {
            var old = raw.oldStart
            var new = raw.newStart
            var lines: [DiffLine] = []
            for line in raw.lines {
                guard let sign = line.first else { continue }
                let text = TranscriptText.sanitize(String(line.dropFirst()))
                let diffLine: DiffLine
                switch sign {
                case "-":
                    diffLine = DiffLine(kind: .removed, text: text, oldNumber: old, newNumber: nil)
                    deletions += 1
                    old += 1
                case "+":
                    diffLine = DiffLine(kind: .added, text: text, oldNumber: nil, newNumber: new)
                    additions += 1
                    new += 1
                case " ":
                    diffLine = DiffLine(kind: .context, text: text, oldNumber: old, newNumber: new)
                    old += 1
                    new += 1
                default:
                    // `\ No newline at end of file` and anything unknown.
                    continue
                }
                if kept < ToolOutput.maxLines {
                    lines.append(diffLine)
                    kept += 1
                }
            }
            if !lines.isEmpty {
                hunks.append(
                    Hunk(
                        oldStart: raw.oldStart,
                        oldCount: raw.oldLines,
                        newStart: raw.newStart,
                        newCount: raw.newLines,
                        header: "",
                        lines: lines
                    )
                )
            }
        }
    }

    /// The hunks of a unified diff without its file headers, as Codex records an edit.
    init(unified diff: String) {
        var patch: [PatchHunk] = []
        for line in Self.lines(of: diff) {
            if let match = line.prefixMatch(of: /@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/),
                let old = Int(match.1), let new = Int(match.3)
            {
                patch.append(
                    PatchHunk(
                        oldStart: old,
                        oldLines: match.2.flatMap { Int($0) } ?? 1,
                        newStart: new,
                        newLines: match.4.flatMap { Int($0) } ?? 1,
                        lines: []
                    )
                )
            } else if !patch.isEmpty {
                patch[patch.count - 1].lines.append(line)
            }
        }
        self.init(patch)
    }
}
