#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How tool calls are named, summarised and grouped in the transcript, following Claude Code.
enum ToolNames {
    static let askUserQuestion = "AskUserQuestion"
    /// The header of questions the user dismissed with Esc.
    static let rejectedQuestions = "User rejected Claude's questions"
    static let agentTools: Set<String> = ["Agent", "Task"]
    static let editTools: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]

    /// Input key that carries the meaning of a call: `Bash(git status)`, `Read(~/x.py)`.
    private static let argumentKey: [String: String] = [
        "Bash": "command",
        "Read": "file_path",
        "Edit": "file_path",
        "MultiEdit": "file_path",
        "Write": "file_path",
        "NotebookEdit": "notebook_path",
        "Grep": "pattern",
        "Glob": "pattern",
        "LS": "path",
        "Task": "description",
        "Agent": "description",
        "WebFetch": "url",
        "WebSearch": "query",
        "Skill": "skill",
        "ExitPlanMode": "plan",
    ]

    private static let displayNames = [
        "Edit": "Update",
        "MultiEdit": "Update",
        "ExitPlanMode": "Updated plan",
        askUserQuestion: "User answered Claude's questions:",
    ]

    private static let categories: [String: ToolCategory] = [
        "Grep": .search,
        "Glob": .search,
        "WebSearch": .search,
        "Read": .read,
        "LS": .list,
        "WebFetch": .fetch,
    ]

    static func displayName(_ name: String) -> String {
        if let tool = MCPToolName(name) { return tool.tool.isEmpty ? tool.server : "\(tool.server) - \(tool.tool)" }
        return displayNames[name] ?? (name.isEmpty ? "tool" : name)
    }

    static func argument(name: String, input: [String: JSONValue]?) -> String {
        guard let input else { return "" }
        if let key = argumentKey[name], let value = input[key]?.stringValue {
            return value.trimming(.whitespacesAndNewlines)
        }
        return ToolArguments.meaning(of: input) ?? ""
    }

    static func purpose(name: String, input: [String: JSONValue]?) -> String? {
        guard name == "Bash", let text = input?["description"]?.stringValue?.trimming(.whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }
        return TranscriptText.sanitize(text)
    }

    static func category(name: String, argument: String) -> ToolCategory {
        name == "Bash" ? ShellLine.category(of: argument) : categories[name] ?? .command
    }

    private static let roles: [String: ToolCall.Role] = [
        askUserQuestion: .question,
        "ExitPlanMode": .plan,
        // `Launching skill: x` repeats the header.
        "Skill": .hiddenOutput,
        "Bash": .shell,
        "Write": .fileWrite,
    ]

    static func role(name: String) -> ToolCall.Role {
        roles[name] ?? .other
    }

    /// A call to `name` without its result yet, named and grouped as Claude Code shows it.
    static func call(id: String, name: String, argument: String, purpose: String? = nil) -> ToolCall {
        ToolCall(
            id: id,
            name: name,
            argument: argument,
            purpose: purpose,
            displayName: displayName(name),
            category: category(name: name, argument: argument),
            role: role(name: name)
        )
    }

    /// The summary line of a folded agent report: `Done (3 tool uses · 25.5k tokens · 18s)`.
    static func agentSummary(_ result: ToolUseResult) -> String {
        let head: String
        switch result.status {
        case "completed", nil: head = "Done"
        case "async_launched": head = "Running in background"
        case let status?:
            let words = status.replacing("_", with: " ")
            head = words.prefix(1).uppercased() + words.dropFirst().lowercased()
        }
        var parts: [String] = []
        if let uses = result.totalToolUseCount {
            parts.append(plural(uses, "tool use"))
        }
        if let tokens = result.totalTokens {
            parts.append("\(formatTokens(tokens)) tokens")
        }
        if let milliseconds = result.totalDurationMs {
            parts.append(formatDuration(milliseconds: milliseconds))
        }
        return parts.isEmpty ? head : "\(head) (\(parts.joined(separator: " · ")))"
    }

    /// The line Claude Code shows instead of folded output, `nil` when it shows the output itself.
    static func resultSummary(name: String, result: ToolUseResult?) -> String? {
        guard let result else { return nil }
        if agentTools.contains(name) {
            return agentSummary(result)
        }
        guard name == "Read" else { return nil }
        if result.resultType == "image" {
            return "Read image"
        }
        return result.numLines.map { "Read \(plural($0, "line"))" }
    }

    static func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return "\((Double(count) / 1_000_000).onePlace)M"
        }
        return count >= 1000 ? "\((Double(count) / 1000).onePlace)k" : String(count)
    }

    static func formatDuration(milliseconds: Int) -> String {
        let seconds = Int((Double(milliseconds) / 1000).rounded(.toNearestOrEven))
        guard seconds >= 60 else { return "\(seconds)s" }
        let (minutes, rest) = seconds.quotientAndRemainder(dividingBy: 60)
        return rest == 0 ? "\(minutes)m" : "\(minutes)m \(rest)s"
    }
}
