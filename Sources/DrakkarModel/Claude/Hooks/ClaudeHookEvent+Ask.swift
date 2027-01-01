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
            ?? AgentAsk.Draft(verb: .use, subject: .text(MCPToolName.titleOrName(of: tool)))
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
}

extension ClaudeHookEvent {
    var activity: String? {
        guard let tool = toolName, !tool.isEmpty else { return nil }
        return toolInput.flatMap { activity(of: tool, $0) } ?? MCPToolName.titleOrName(of: tool)
    }

    private func activity(of tool: String, _ input: ToolInput) -> String? {
        switch tool {
        case "Edit", "MultiEdit", "NotebookEdit":
            input.filePath.flatMap(nonEmpty).map { ToolActivity.file("Edit", $0) }
        case "Write", "Read": input.filePath.flatMap(nonEmpty).map { ToolActivity.file(tool, $0) }
        case "Bash": input.command.flatMap(nonEmpty).flatMap { ToolActivity.command($0, in: cwd) }
        case "Grep", "Glob": input.pattern.flatMap(nonEmpty).map(ToolActivity.search)
        case "WebSearch": input.query.flatMap(nonEmpty).map(ToolActivity.search)
        default: nil
        }
    }
}

/// `text`, `nil` when it is empty or only whitespace.
private func nonEmpty(_ text: String) -> String? {
    text.allSatisfy(\.isWhitespace) ? nil : text
}
