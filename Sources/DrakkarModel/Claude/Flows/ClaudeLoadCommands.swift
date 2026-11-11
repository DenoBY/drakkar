/// What Claude Code runs by itself as it loads a skill, command or agent file: each `` !`command` `` and ` ```! `
/// block of its text.
package struct ClaudeLoadCommands: FlowLoadCommands {
    package init() {}

    /// Every command a text runs as Claude Code loads it, in order; whatever makes it run something is always listed:
    /// each ` ```! ` block whole, as written, then each `` !`command` `` outside those blocks, or else the first
    /// command ``loadCommand(in:)`` finds.
    package func loadCommands(in text: String) -> [String] {
        Self.commands(in: text)
    }

    /// Every command a text runs, as ``loadCommands(in:)`` lists them.
    package static func commands(in body: String) -> [String] {
        let commands = allCommands(in: body)
        guard commands.isEmpty, let first = loadCommand(in: body) else { return commands }
        return [first]
    }

    /// Every command a text runs as Claude Code loads it, in order: each ` ```! ` block whole, as written, then each
    /// `` !`command` `` outside those blocks.
    package static func allCommands(in body: String) -> [String] {
        var blocks: [String] = []
        var block: [String]?
        var rest: [String] = []
        // By scalars: a `\r\n` is one character, and its line still ends at the `\n`.
        for piece in body.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(String.UnicodeScalarView(piece))
            let trimmed = line.trimming(.whitespaces)
            if block == nil, trimmed.hasPrefix("```!") {
                block = [line]
            } else if block != nil {
                block?.append(line)
                if trimmed == "```" {
                    blocks.append(block?.joined(separator: "\n") ?? "")
                    block = nil
                }
            } else {
                rest.append(line)
            }
        }
        // An unclosed block runs to the end of the text.
        if let block { blocks.append(block.joined(separator: "\n")) }
        var inline: [String] = []
        var text = Substring(rest.joined(separator: "\n"))
        while let start = text.firstRange(of: "!`") {
            let after = text[start.upperBound...]
            let command = after.prefix { $0 != "`" && $0 != "\n" }
            if !String(command).trimming(.whitespaces).isEmpty { inline.append("!`\(command)`") }
            text = after.dropFirst(command.count)
        }
        return blocks + inline
    }

    /// The first command a text runs as Claude Code loads it: `` !`git status` `` or `a ```! block`.
    package static func loadCommand(in body: String) -> String? {
        if let start = body.firstRange(of: "!`") {
            let rest = body[start.upperBound...]
            let command = rest.prefix { $0 != "`" && $0 != "\n" }
            return "!`\(command)`"
        }
        if body.contains("```!") { return "a ```! block" }
        return nil
    }
}
