import DrakkarModel

extension ClaudeHookEvent {
    /// Tells what the agent asks the user with this event's tool.
    ///
    /// A tool Drakkar does not know, or one whose input lacks what it would show, is `Asks to use` with the
    /// tool's name.
    ///
    /// - Returns: The verb and its subject, still to be shown for the workspace; `nil` for an event without
    ///   a tool.
    package var ask: AgentAsk.Draft? {
        guard let tool = toolName, !tool.isEmpty else { return nil }
        return Self.ask(tool, toolInput ?? ToolInput())
            ?? AgentAsk.Draft(verb: .use, subject: .text(Self.toolTitle(tool)))
    }

    /// Tools that ask about one file, by name.
    private static let fileVerbs: [String: AgentAsk.Verb] = [
        "Edit": .edit, "MultiEdit": .edit, "NotebookEdit": .edit, "Write": .write, "Read": .read,
    ]

    /// What `tool` asks with `input`; `nil` for a tool Drakkar does not know or an input without what it
    /// would show.
    private static func ask(_ tool: String, _ input: ToolInput) -> AgentAsk.Draft? {
        if let verb = fileVerbs[tool] {
            return input.filePath.flatMap(nonEmpty).map { AgentAsk.Draft(verb: verb, subject: .path($0)) }
        }
        switch tool {
        case "AskUserQuestion":
            let questions = input.questions.compactMap(nonEmpty)
            return questions.first.map {
                AgentAsk.Draft(verb: .answer, subject: .text($0), moreQuestions: questions.count - 1)
            }
        case "ExitPlanMode":
            return AgentAsk.Draft(verb: .answer, subject: .text("Approve the plan?"))
        case "Bash":
            // A command with no line of text shows nothing.
            return input.command.flatMap(nonEmpty).map { AgentAsk.Draft(verb: .run, subject: .command($0)) }
        case "WebFetch":
            return input.url.flatMap(nonEmpty).map {
                AgentAsk.Draft(verb: .fetch, subject: .text($0.hasPrefix("https://") ? String($0.dropFirst(8)) : $0))
            }
        case "WebSearch":
            return input.query.flatMap(nonEmpty).map { AgentAsk.Draft(verb: .search, subject: .text($0)) }
        default:
            return nil
        }
    }

    /// `drakkar › create_workspaces` for an MCP tool's `mcp__drakkar__create_workspaces`; other tools by
    /// name.
    static func toolTitle(_ tool: String) -> String {
        let prefix = "mcp__"
        guard tool.hasPrefix(prefix), let split = tool.dropFirst(prefix.count).firstRange(of: "__") else {
            return tool
        }
        let name = tool[split.upperBound...]
        let server = tool[tool.index(tool.startIndex, offsetBy: prefix.count)..<split.lowerBound]
        return server.isEmpty || name.isEmpty ? tool : "\(server) › \(name)"
    }
}

/// `text`, `nil` when it is empty or only whitespace.
private func nonEmpty(_ text: String) -> String? {
    text.allSatisfy(\.isWhitespace) ? nil : text
}
