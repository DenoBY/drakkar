import DrakkarModel
import Foundation

/// What Claude Code runs by itself as it loads a skill, command or agent file, and how such a file
/// names itself.
///
/// Claude Code runs each `` !`command` `` and ` ```! ` block of the text as it loads the file, and
/// some header keys run or allow something; approvals and the Allow of an imported plugin hang on
/// what this reads.
enum ClaudeSkillMarkdown {
    /// What a skill, command or agent file runs by itself, `nil` for plain text: a header key that
    /// runs or allows something (`allowed-tools`, `hooks`, `mcpServers`, `permissionMode`) or that
    /// Drakkar does not know, or the first `` !`command` `` (or ` ```! ` block) Claude Code runs as it
    /// loads the file.
    static func runs(markdown text: String) -> String? {
        let (header, body) = Frontmatter.split(text)
        if let tools = header.value("allowed-tools") { return "allowed-tools: \(tools)" }
        guard header.isPlain else { return "a header Drakkar cannot read" }
        // Hooks and servers are nested YAML Drakkar does not read; the key alone says it runs.
        if let key = header.keys.first(where: runningHeaderKeys.contains) { return "\(key) in its header" }
        if let key = header.keys.first(where: { !quietHeaderKeys.contains($0) }) { return "unknown header key \(key)" }
        return runs(body: body)
    }

    /// Header keys that run or allow something by themselves.
    private static let runningHeaderKeys: Set<String> = ["allowed-tools", "hooks", "mcpServers", "permissionMode"]

    /// Header keys of skills, commands and agents that only describe the file or what the agent may do
    /// when it asks as usual; any other key, a new one included, asks Allow.
    private static let quietHeaderKeys: Set<String> = [
        "name", "description", "when_to_use", "argument-hint", "arguments", "disable-model-invocation",
        "user-invocable", "model", "effort", "context", "agent", "paths", "shell", "license", "version",
        "metadata", "compatibility", "tools", "disallowedTools", "maxTurns", "skills", "memory", "background",
        "isolation", "color", "initialPrompt", "author", "tags", "category", "title", "keywords", "globs",
        "homepage", "repository",
    ]

    /// The first `` !`command` `` (or ` ```! ` block) in the text below a header, `nil` for none.
    static func runs(body: String) -> String? {
        loadCommand(in: body).map { "runs \($0)" }
    }

    /// Every command a text runs as Claude Code loads it, in order; whatever makes it run something is
    /// always listed: each ` ```! ` block whole, as written, then each `` !`command` `` outside those
    /// blocks, or else the first command ``loadCommand(in:)`` finds.
    static func commands(in body: String) -> [String] {
        let commands = loadCommands(in: body)
        guard commands.isEmpty, let first = loadCommand(in: body) else { return commands }
        return [first]
    }

    /// Every command a text runs as Claude Code loads it, in order: each ` ```! ` block whole, as
    /// written, then each `` !`command` `` outside those blocks.
    static func loadCommands(in body: String) -> [String] {
        var blocks: [String] = []
        var block: [String]?
        var rest: [String] = []
        for line in body.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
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
        while let start = text.range(of: "!`") {
            let after = text[start.upperBound...]
            let command = after.prefix { $0 != "`" && $0 != "\n" }
            if !command.trimmingCharacters(in: .whitespaces).isEmpty { inline.append("!`\(command)`") }
            text = after.dropFirst(command.count)
        }
        return blocks + inline
    }

    /// The first command a text runs as Claude Code loads it: `` !`git status` `` or `a ```! block`.
    static func loadCommand(in body: String) -> String? {
        if let start = body.range(of: "!`") {
            let rest = body[start.upperBound...]
            let command = rest.prefix { $0 != "`" && $0 != "\n" }
            return "!`\(command)`"
        }
        if body.contains("```!") { return "a ```! block" }
        return nil
    }

    /// The item a skill, command or agent file describes: its `name`, or `fallback` without one.
    ///
    /// - Parameters:
    ///   - text: The file's text.
    ///   - fallback: The name Claude Code uses when the header has none: the skill's folder, the
    ///     command's or agent's file without `.md`.
    /// - Returns: The item, its description on one line.
    static func item(markdown text: String, fallback: String) -> FlowPluginItem {
        let (header, _) = Frontmatter.split(text)
        return FlowPluginItem(
            name: header.value("name") ?? fallback,
            description: Frontmatter.oneLine(header.value("description") ?? "")
        )
    }
}
