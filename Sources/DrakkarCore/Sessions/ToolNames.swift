import Foundation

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

    /// For unknown tools (MCP, plugins) the first string input is often a project path or a level,
    /// so these keys are tried first.
    private static let fallbackKeys = ["code", "command", "query", "prompt", "description", "text", "name"]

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

    private static let bashCategories: [String: ToolCategory] = [
        "grep": .search, "rg": .search, "ag": .search, "ack": .search, "find": .search, "fd": .search,
        "ls": .list, "tree": .list,
    ]

    private static let mcpPrefix = "mcp__"

    static func displayName(_ name: String) -> String {
        if name.hasPrefix(mcpPrefix) {
            let rest = name.dropFirst(mcpPrefix.count)
            guard let separator = rest.range(of: "__") else { return String(rest) }
            return "\(rest[..<separator.lowerBound]) - \(rest[separator.upperBound...])"
        }
        return displayNames[name] ?? (name.isEmpty ? "tool" : name)
    }

    static func argument(name: String, input: [String: JSONValue]?) -> String {
        guard let input else { return "" }
        if let key = argumentKey[name], let value = input[key]?.string {
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for key in fallbackKeys {
            if let value = input[key]?.string {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // Dictionaries have no order; the smallest key keeps the choice stable between runs.
        let firstString = input.keys.sorted().lazy.compactMap { input[$0]?.string }.first
        return firstString?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func category(name: String, argument: String) -> ToolCategory {
        name == "Bash" ? bashCategory(argument) : categories[name] ?? .command
    }

    /// The category of a shell command by the program it runs: `ls` lists, `grep` searches.
    static func bashCategory(_ command: String) -> ToolCategory {
        let separators = CharacterSet(charactersIn: ";&|\n")
        for part in command.components(separatedBy: separators) {
            for word in part.split(whereSeparator: \.isWhitespace) {
                // `VAR=1 grep …`: the assignment is not the program.
                if word.split(separator: "/", omittingEmptySubsequences: false).first?.contains("=") == true {
                    continue
                }
                let program = String(word.split(separator: "/").last ?? word)
                // `cd dir && grep …`: the segment says nothing until the command itself.
                if program == "cd" { break }
                return bashCategories[program] ?? .command
            }
        }
        return .command
    }

    /// The summary line of a folded agent report: `Done (3 tool uses · 25.5k tokens · 18s)`.
    static func agentSummary(_ result: ToolUseResult) -> String {
        let head: String
        switch result.status {
        case "completed", nil: head = "Done"
        case "async_launched": head = "Running in background"
        case let status?:
            let words = status.replacingOccurrences(of: "_", with: " ")
            head = words.prefix(1).uppercased() + words.dropFirst().lowercased()
        }
        var parts: [String] = []
        if let uses = result.totalToolUseCount {
            parts.append(TranscriptText.plural(uses, "tool use"))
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
        return result.numLines.map { "Read \(TranscriptText.plural($0, "line"))" }
    }

    static func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        }
        return count >= 1000 ? String(format: "%.1fk", Double(count) / 1000) : String(count)
    }

    static func formatDuration(milliseconds: Int) -> String {
        let seconds = Int((Double(milliseconds) / 1000).rounded(.toNearestOrEven))
        guard seconds >= 60 else { return "\(seconds)s" }
        let (minutes, rest) = seconds.quotientAndRemainder(dividingBy: 60)
        return rest == 0 ? "\(minutes)m" : "\(minutes)m \(rest)s"
    }
}
