import DrakkarCore
import DrakkarModel

/// Syntax colours of every line a diff can show, from Core's highlighter in the language of
/// the file's path.
///
/// Core's highlighter parses whole texts so block comments and multi-line strings colour right: the
/// new file is highlighted as one text and so is the old one rebuilt from it; when the full text is
/// unknown, or does not fit the diff, lines are highlighted with the rest of their hunk's side.
/// Building it is linear in the file and runs off the main actor; drawing only looks tokens up.
package nonisolated struct DiffSyntaxColors: Sendable {
    /// Tokens of each line, ranges relative to the line.
    private let tokensByLine: [DiffLineID: [SyntaxToken]]

    /// Colours for no lines, used until the real ones are ready.
    package static let none = DiffSyntaxColors(tokensByLine: [:])

    private init(tokensByLine: [DiffLineID: [SyntaxToken]]) {
        self.tokensByLine = tokensByLine
    }

    /// Highlights a document off the caller's actor.
    ///
    /// - Parameter document: The diff and, when known, the full new text.
    /// - Returns: Colours of its lines; empty when the path has no known language.
    @concurrent
    package static func make(for document: DiffDocument) async -> DiffSyntaxColors {
        DiffSyntaxColors(document: document)
    }

    /// Highlights a document on the current thread.
    package init(document: DiffDocument) {
        guard let language = SyntaxLanguage.forPath(document.diff.change.path) else {
            self.init(tokensByLine: [:])
            return
        }
        var tokens: [DiffLineID: [SyntaxToken]] = [:]
        var isOldHighlighted = false
        if let lines = document.newFileLines {
            let perLine = Self.highlight(lines, language: language)
            for (offset, lineTokens) in perLine.enumerated() where !lineTokens.isEmpty {
                tokens[.new(offset + 1)] = lineTokens
            }
            // The old file highlighted whole: a removed line inside a comment opened above its hunk is a comment
            // too, as the new side shows it. A cancelled highlighting (another document came) stops between
            // texts; its colours are never shown. An old file too long to highlight whole falls back to its
            // hunks, which still colour the removed lines.
            if !Task.isCancelled, let old = Self.oldLines(lines, hunks: document.diff.hunks), Self.fitsHighlighter(old)
            {
                let diffLines = document.diff.hunks.flatMap(\.lines)
                let removed = Set(diffLines.filter { $0.kind == .removed }.compactMap(\.oldNumber))
                for (offset, lineTokens) in Self.highlight(old, language: language).enumerated()
                where removed.contains(offset + 1) {
                    tokens[.old(offset + 1)] = lineTokens
                }
                isOldHighlighted = true
            }
        }
        let sides: [DiffLine.Kind] = document.newFileLines == nil ? [.removed, .added] : [.removed]
        for hunk in document.diff.hunks where !isOldHighlighted {
            guard !Task.isCancelled else { break }
            for side in sides {
                let sideLines = hunk.lines.filter { $0.kind == .context || $0.kind == side }
                let perLine = Self.highlight(sideLines.map(\.text), language: language)
                // Context lines are new-file lines too: without the full text the new side colours them.
                for (line, lineTokens) in zip(sideLines, perLine) where line.kind == side || side == .added {
                    let id: DiffLineID = side == .removed ? .old(line.oldNumber ?? 0) : .new(line.newNumber ?? 0)
                    tokens[id] = lineTokens
                }
            }
        }
        self.init(tokensByLine: tokens)
    }

    /// Returns the tokens of a line; empty for plain text or a line not in the document.
    package func tokens(for line: DiffLineID) -> [SyntaxToken] {
        tokensByLine[line] ?? []
    }

    /// The old file rebuilt from the new one, each hunk's new side put back to its old side; `nil` when
    /// the hunks do not fit the new text (it was read at another moment than the diff).
    static func oldLines(_ newLines: [String], hunks: [Hunk]) -> [String]? {
        var old: [String] = []
        var next = 0
        for hunk in hunks {
            // Git numbers an empty side by the line before it.
            let start = hunk.newCount == 0 ? hunk.newStart : hunk.newStart - 1
            let oldStart = hunk.oldCount == 0 ? hunk.oldStart : hunk.oldStart - 1
            guard start >= next, start + hunk.newCount <= newLines.count else { return nil }
            old += newLines[next..<start]
            guard old.count == oldStart else { return nil }
            for line in hunk.lines {
                if line.kind == .removed {
                    old.append(line.text)
                    continue
                }
                guard let number = line.newNumber, newLines.indices.contains(number - 1),
                    newLines[number - 1] == line.text
                else { return nil }
                if line.kind == .context { old.append(line.text) }
            }
            next = start + hunk.newCount
        }
        return old + newLines[next...]
    }

    /// True when `lines` joined are short enough for the highlighter to colour.
    private static func fitsHighlighter(_ lines: [String]) -> Bool {
        var length = max(lines.count - 1, 0)
        for line in lines {
            length += line.utf16.count
            if length > SyntaxHighlighter.maximumLength { return false }
        }
        return true
    }

    /// The syntax colours of each of `lines`, relative to its start.
    static func highlight(_ lines: [String], language: SyntaxLanguage) -> [[SyntaxToken]] {
        perLine(SyntaxHighlighter.tokens(in: lines.joined(separator: "\n"), language: language), lines)
    }

    /// Splits tokens of lines joined with `\n` into tokens of each line, relative to its start.
    static func perLine(_ tokens: [SyntaxToken], _ lines: [String]) -> [[SyntaxToken]] {
        var result: [[SyntaxToken]] = []
        result.reserveCapacity(lines.count)
        var tokenIndex = 0
        var lineStart = 0
        for line in lines {
            let lineEnd = lineStart + line.utf16.count
            var lineTokens: [SyntaxToken] = []
            while tokenIndex < tokens.count, tokens[tokenIndex].range.lowerBound < lineEnd {
                let token = tokens[tokenIndex]
                let lower = max(token.range.lowerBound, lineStart)
                let upper = min(token.range.upperBound, lineEnd)
                if upper > lower {
                    lineTokens.append(
                        SyntaxToken(
                            range: (lower - lineStart)..<(upper - lineStart),
                            role: token.role,
                            style: token.style
                        )
                    )
                }
                // A token running past this line (a multi-line string) continues on the next one.
                guard token.range.upperBound <= lineEnd + 1 else { break }
                tokenIndex += 1
            }
            result.append(lineTokens)
            lineStart = lineEnd + 1
        }
        return result
    }
}
