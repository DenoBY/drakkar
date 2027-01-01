import DrakkarCore
import Foundation

/// Code coloured by ``SyntaxHighlighter``, split into runs of transcript lines.
nonisolated enum TranscriptSyntax {
    /// Runs of every line of `code`, highlighted as one text so block comments and multi-line
    /// strings carry over lines; plain runs when `language` is `nil`.
    static func lines(_ code: [String], language: SyntaxLanguage?) -> [[TranscriptRun]] {
        guard let language else {
            return code.map { [TranscriptRun(text: $0, ink: .terminal)] }
        }
        let tokens = SyntaxHighlighter.tokens(inExcerpt: code.joined(separator: "\n"), language: language)
        var result: [[TranscriptRun]] = []
        var lineStart = 0
        var next = 0
        for line in code {
            let length = line.utf16.count
            let range = lineStart..<(lineStart + length)
            while next < tokens.count, tokens[next].range.upperBound <= range.lowerBound {
                next += 1
            }
            var local: [SyntaxToken] = []
            var index = next
            while index < tokens.count, tokens[index].range.lowerBound < range.upperBound {
                let clamped = tokens[index].range.clamped(to: range)
                if !clamped.isEmpty {
                    local.append(
                        SyntaxToken(
                            range: (clamped.lowerBound - lineStart)..<(clamped.upperBound - lineStart),
                            role: tokens[index].role,
                            style: tokens[index].style
                        )
                    )
                }
                index += 1
            }
            result.append(runs(line, tokens: local, marks: [], mark: nil))
            lineStart += length + 1
        }
        return result
    }

    /// Runs of one line with syntax colours and, over `marks`, a background such as changed words.
    ///
    /// Token and mark ranges are UTF-16 offsets in `line`.
    static func runs(_ line: String, tokens: [SyntaxToken], marks: [Range<Int>], mark: TranscriptMark?)
        -> [TranscriptRun]
    {
        let units = Array(line.utf16)
        guard !tokens.isEmpty || !marks.isEmpty else {
            return [TranscriptRun(text: line, ink: .terminal)]
        }
        var cuts = Set([0, units.count])
        for token in tokens {
            cuts.insert(min(token.range.lowerBound, units.count))
            cuts.insert(min(token.range.upperBound, units.count))
        }
        for range in marks {
            cuts.insert(min(range.lowerBound, units.count))
            cuts.insert(min(range.upperBound, units.count))
        }
        let bounds = cuts.sorted()
        var runs: [TranscriptRun] = []
        for (start, end) in zip(bounds, bounds.dropFirst()) where start < end {
            let token = tokens.first { $0.range.contains(start) }
            let style = token?.style ?? []
            let isMarked = marks.contains { $0.contains(start) }
            runs.append(
                TranscriptRun(
                    text: String(decoding: units[start..<end], as: UTF16.self),
                    ink: token.map { .syntax($0.role) } ?? .terminal,
                    isBold: style.contains(.bold),
                    isItalic: style.contains(.italic),
                    isUnderlined: style.contains(.underline),
                    mark: isMarked ? mark : nil
                )
            )
        }
        return runs
    }
}
