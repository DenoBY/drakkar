import DrakkarCore

/// Syntax colours of a diff's lines, from Core's highlighter in the language of the file's path.
///
/// Core's lexer reads whole texts, so block comments and multi-line strings colour right:
/// the new file is lexed once, the first time one of its lines is drawn; removed lines (and new
/// ones when the full text is unknown) are lexed with the rest of their hunk's side. Results
/// are kept per line.
package final class DiffHighlighter {
    private let language: SyntaxLanguage?
    private let newLines: [String]?
    private let hunks: [Hunk]
    /// Tokens of each new-file line, filled on first use.
    private var newFileTokens: [[SyntaxToken]]?
    /// Hunk index of every line the hunks carry, filled on first use.
    private var hunkOfLine: [DiffLineID: Int]?
    /// Tokens of hunk lines by id, filled hunk by hunk.
    private var hunkTokens: [DiffLineID: [SyntaxToken]] = [:]
    private var lexedHunks: Set<Int> = []

    /// Creates the colours of a document; plain when its path has no known language.
    package init(document: DiffDocument) {
        language = SyntaxLanguage.forPath(document.diff.change.path)
        newLines = document.newFileLines
        hunks = document.diff.hunks
    }

    /// Returns the tokens of a line, with ranges relative to the line.
    ///
    /// - Parameters:
    ///   - line: Which line of the diff.
    ///   - text: Its text; a line not found in the document is lexed alone.
    /// - Returns: Tokens in order; empty for plain text or an unknown language.
    package func tokens(for line: DiffLineID, text: String) -> [SyntaxToken] {
        guard let language else { return [] }
        if case .new(let number) = line, let newLines, newLines.indices.contains(number - 1),
            newLines[number - 1] == text
        {
            return newFileTokens(language: language, lines: newLines)[number - 1]
        }
        if let hunk = hunkIndex(of: line) {
            lexHunk(hunk, language: language)
            if let tokens = hunkTokens[line] {
                return tokens
            }
        }
        return SyntaxHighlighter.tokens(in: text, language: language)
    }

    private func newFileTokens(language: SyntaxLanguage, lines: [String]) -> [[SyntaxToken]] {
        if let newFileTokens {
            return newFileTokens
        }
        let tokens = Self.perLine(
            SyntaxHighlighter.tokens(in: lines.joined(separator: "\n"), language: language),
            lines
        )
        newFileTokens = tokens
        return tokens
    }

    private func hunkIndex(of line: DiffLineID) -> Int? {
        if hunkOfLine == nil {
            var map: [DiffLineID: Int] = [:]
            for (index, hunk) in hunks.enumerated() {
                for diffLine in hunk.lines {
                    if let old = diffLine.oldNumber, diffLine.kind == .removed {
                        map[.old(old)] = index
                    } else if let new = diffLine.newNumber {
                        map[.new(new)] = index
                    }
                }
            }
            hunkOfLine = map
        }
        return hunkOfLine?[line]
    }

    /// Lexes both sides of a hunk: context with removed lines, context with added lines.
    private func lexHunk(_ index: Int, language: SyntaxLanguage) {
        guard lexedHunks.insert(index).inserted else { return }
        let lines = hunks[index].lines
        for side in [DiffLine.Kind.removed, .added] {
            let sideLines = lines.filter { $0.kind == .context || $0.kind == side }
            let texts = sideLines.map(\.text)
            let tokens = Self.perLine(
                SyntaxHighlighter.tokens(in: texts.joined(separator: "\n"), language: language),
                texts
            )
            for (line, lineTokens) in zip(sideLines, tokens) where line.kind == side {
                let id: DiffLineID = side == .removed ? .old(line.oldNumber ?? 0) : .new(line.newNumber ?? 0)
                hunkTokens[id] = lineTokens
            }
        }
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
                    lineTokens.append(SyntaxToken(range: (lower - lineStart)..<(upper - lineStart), role: token.role))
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
