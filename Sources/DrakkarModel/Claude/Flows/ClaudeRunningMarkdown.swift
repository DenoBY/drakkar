/// What a skill's or a subagent's file makes Claude Code run or allow by itself: approvals hang on what this reads.
enum ClaudeRunningMarkdown {
    /// The header keys of `text` that run or allow something or that Drakkar does not know, then each command Claude Code
    /// runs as it loads the file.
    static func runs(in text: String) -> [String] {
        let (header, _) = Frontmatter.split(text)
        var runs: [String] = []
        if let tools = header.value("allowed-tools") { runs.append("allowed-tools: \(tools)") }
        if !header.isPlain { runs.append("a header Drakkar cannot read") }
        // Hooks and servers are nested YAML Drakkar does not read; the key alone says it runs.
        for key in header.keys where key != "allowed-tools" || runs.isEmpty {
            if runningHeaderKeys.contains(key) {
                runs.append("\(key) in its header")
            } else if !quietHeaderKeys.contains(key) {
                runs.append("unknown header key \(key)")
            }
        }
        return runs + ClaudeLoadCommands.commands(in: text)
    }

    /// Header keys that run or allow something by themselves.
    private static let runningHeaderKeys: Set<String> = ["allowed-tools", "hooks", "mcpServers", "permissionMode"]

    /// Header keys that only describe the file or what the agent may do when it asks as usual; any other key, a new one
    /// included, asks Allow.
    private static let quietHeaderKeys: Set<String> = [
        "name", "description", "when_to_use", "argument-hint", "arguments", "disable-model-invocation",
        "user-invocable", "model", "effort", "context", "agent", "paths", "shell", "license", "version",
        "metadata", "compatibility", "tools", "disallowedTools", "maxTurns", "skills", "memory", "background",
        "isolation", "color", "initialPrompt", "author", "tags", "category", "title", "keywords", "globs",
        "homepage", "repository",
    ]
}
