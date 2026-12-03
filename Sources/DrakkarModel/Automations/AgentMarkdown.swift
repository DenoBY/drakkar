/// Markdown an automation's agent sends to the Inbox.
package enum AgentMarkdown {
    /// Returns `text` with its `\n` and `\t` escapes as real line breaks and tabs, when it was escaped twice.
    ///
    /// An agent sometimes escapes a tool's string argument twice: every line break reaches Drakkar as a backslash and
    /// an `n`, and the card shows them in place of paragraphs and lists. Such text has no real line break, so text
    /// with one is taken as written. So is text whose every `\n` is inside an inline code span, such as
    /// `` `split("\n")` ``: the escapes of a code span are left as they are. `\\` stays too, so that `\\n` is never
    /// read as a line break.
    ///
    /// - Parameter text: What the agent sent.
    /// - Returns: The text with its line breaks, or `text` itself when it has nothing to unescape.
    package static func withLineBreaks(_ text: String) -> String {
        guard !text.contains(where: \.isNewline) else { return text }
        let scalars = Array(text.unicodeScalars)
        var unescaped = String.UnicodeScalarView()
        var hasEscapedBreak = false
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "`" {
                let run = backticks(in: scalars, from: index)
                // A fence of three or more needs the line breaks after it, so only a shorter run opens a code span.
                let end = run < 3 ? closing(run, in: scalars, from: index + run) : nil
                let next = end.map { $0 + run } ?? index + run
                unescaped.append(contentsOf: scalars[index..<next])
                index = next
                continue
            }
            if scalar == "\\", index + 1 < scalars.count {
                switch scalars[index + 1] {
                case "n":
                    unescaped.append("\n")
                    hasEscapedBreak = true
                case "t":
                    unescaped.append("\t")
                default:
                    unescaped.append(contentsOf: scalars[index...index + 1])
                }
                index += 2
                continue
            }
            unescaped.append(scalar)
            index += 1
        }
        return hasEscapedBreak ? String(unescaped) : text
    }

    /// Counts the backticks of the run that starts at `start`.
    private static func backticks(in scalars: [Unicode.Scalar], from start: Int) -> Int {
        var end = start
        while end < scalars.count, scalars[end] == "`" { end += 1 }
        return end - start
    }

    /// Finds the run of exactly `length` backticks that closes a code span, at or after `start`.
    ///
    /// - Returns: Where the run starts, `nil` when none closes the span.
    private static func closing(_ length: Int, in scalars: [Unicode.Scalar], from start: Int) -> Int? {
        var index = start
        while index < scalars.count {
            guard scalars[index] == "`" else {
                index += 1
                continue
            }
            let run = backticks(in: scalars, from: index)
            if run == length { return index }
            index += run
        }
        return nil
    }
}
