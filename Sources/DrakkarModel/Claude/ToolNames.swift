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
            guard let separator = rest.firstRange(of: "__") else { return String(rest) }
            return "\(rest[..<separator.lowerBound]) - \(rest[separator.upperBound...])"
        }
        return displayNames[name] ?? (name.isEmpty ? "tool" : name)
    }

    static func argument(name: String, input: [String: JSONValue]?) -> String {
        guard let input else { return "" }
        if let key = argumentKey[name], let value = input[key]?.stringValue {
            return value.trimming(.whitespacesAndNewlines)
        }
        for key in fallbackKeys {
            if let value = input[key]?.stringValue {
                return value.trimming(.whitespacesAndNewlines)
            }
        }
        // Dictionaries have no order; the smallest key keeps the choice stable between runs.
        let firstString = input.keys.sorted().lazy.compactMap { input[$0]?.stringValue }.first
        return firstString?.trimming(.whitespacesAndNewlines) ?? ""
    }

    static func category(name: String, argument: String) -> ToolCategory {
        name == "Bash" ? bashCategory(argument) : categories[name] ?? .command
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
    static func call(id: String, name: String, argument: String) -> ToolCall {
        ToolCall(
            id: id,
            name: name,
            argument: argument,
            displayName: displayName(name),
            category: category(name: name, argument: argument),
            role: role(name: name)
        )
    }

    /// Programs that only shape what a search or a listing piped into them prints.
    private static let pipeFilters: Set<String> = ["head", "tail", "sort", "uniq", "wc", "cut", "tr", "column", "nl"]

    /// Options of a search program that run commands, delete what it finds or write files.
    private static let runningOptions: [String: Set<String>] = [
        "find": ["-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls"],
        "fd": ["-x", "--exec", "-X", "--exec-batch"],
        "rg": ["--pre"],
    ]

    /// The category of a shell command by the programs it runs: `ls` lists, `grep` searches.
    ///
    /// Every command of the line has to search or list for the call to fold: `ls && rm -rf build`
    /// is a command, as the `rm` would hide in the fold otherwise. So is a line that writes a file
    /// or runs a command substitution. A search piped into `head` or `sort` is still a search.
    static func bashCategory(_ command: String) -> ToolCategory {
        guard let parts = commands(of: command) else { return .command }
        var category: ToolCategory?
        for (part, isPiped) in parts {
            let words = part.split(whereSeparator: \.isWhitespace)
            // `VAR=1 grep …`: the assignment is not the program.
            guard
                let index = words.firstIndex(where: {
                    $0.split(separator: "/", omittingEmptySubsequences: false).first?.contains("=") != true
                })
            else { continue }
            let word = words[index]
            let program = String(word.split(separator: "/").last ?? word)
            // `cd dir && grep …`: moving says nothing about the work.
            if program == "cd" { continue }
            if isPiped, pipeFilters.contains(program) { continue }
            guard let found = bashCategories[program] else { return .command }
            if let options = runningOptions[program], words[index...].contains(where: { isOption($0, in: options) }) {
                return .command
            }
            category = category ?? found
        }
        return category ?? .command
    }

    /// True for `--pre` and `--pre=cmd` alike.
    private static func isOption(_ word: Substring, in options: Set<String>) -> Bool {
        options.contains(String(word.prefix { $0 != "=" }))
    }

    /// The quoting in force at a point of a shell line.
    private enum Quote {
        case single
        case double
        /// `$'…'`, where a backslash escapes the next character, a quote too.
        case ansiC

        /// The quote that `character`, followed by `next`, opens outside quotes.
        init?(opening character: Character, next: Character?) {
            switch character {
            case "'": self = .single
            case "\"": self = .double
            case "$" where next == "'": self = .ansiC
            default: return nil
            }
        }

        var openingLength: Int { self == .ansiC ? 2 : 1 }
        var hasEscapes: Bool { self != .single }
        var closing: Character { self == .double ? "\"" : "'" }
    }

    /// True for the start of a command substitution, `` `…` `` or `$(…)`.
    private static func substitutes(_ character: Character, next: Character?) -> Bool {
        character == "`" || (character == "$" && next == "(")
    }

    /// The simple commands of a shell line, each with whether its input is piped from the one before.
    ///
    /// Splits on `;`, `&&`, `||`, `|`, `&` and new lines outside quotes; `2>&1` and `&>` stay
    /// redirections. `nil` when the line runs or writes more than its commands show: a command
    /// substitution, a process substitution or a redirection to a file other than `/dev/null`.
    private static func commands(of line: String) -> [(text: Substring, isPiped: Bool)]? {
        var parts: [(Substring, Bool)] = []
        var quote: Quote?
        var start = line.startIndex
        var isPiped = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            let next = line[line.index(after: index)...].first
            if let open = quote {
                if character == "\\", open.hasEscapes {
                    index = line.index(index, offsetBy: 2, limitedBy: line.endIndex) ?? line.endIndex
                    continue
                }
                if character == open.closing {
                    quote = nil
                } else if open == .double, substitutes(character, next: next) {
                    return nil
                }
            } else if let opened = Quote(opening: character, next: next) {
                quote = opened
                index = line.index(index, offsetBy: opened.openingLength)
                continue
            } else if character == "\\" {
                index = line.index(index, offsetBy: 2, limitedBy: line.endIndex) ?? line.endIndex
                continue
            } else if substitutes(character, next: next) || writes(at: index, in: line) {
                return nil
            } else if let (length, pipes) = separator(at: index, in: line) {
                parts.append((line[start..<index], isPiped))
                isPiped = pipes
                index = line.index(index, offsetBy: length)
                start = index
                continue
            }
            index = line.index(after: index)
        }
        parts.append((line[start...], isPiped))
        return parts
    }

    /// True when the unquoted character at `index` starts a redirection to a file other than
    /// `/dev/null`, or a process substitution.
    ///
    /// `>&2` and `2>&1` only point one stream at another; `<` reads, and `<(…)` runs a command.
    private static func writes(at index: String.Index, in line: String) -> Bool {
        let character = line[index]
        var target = line.index(after: index)
        if character == "<" { return line[target...].first == "(" }
        guard character == ">", index == line.startIndex || line[line.index(before: index)] != ">" else {
            return false
        }
        while let next = line[target...].first, next == ">" || next == "|" {
            target = line.index(after: target)
        }
        if line[target...].first == "&" {
            target = line.index(after: target)
            if let next = line[target...].first, next.isNumber || next == "-" { return false }
        }
        let file = line[target...].drop { $0 == " " || $0 == "\t" }
            .prefix { !$0.isWhitespace && !";|&<>()".contains($0) }
        return file != "/dev/null"
    }

    /// The control operator at `index`: its length, and whether it pipes into the next command.
    private static func separator(at index: String.Index, in line: String) -> (length: Int, pipes: Bool)? {
        let following = line[line.index(after: index)...].first
        switch line[index] {
        case ";", "\n":
            return (1, false)
        case "|":
            return following == "|" ? (2, false) : (1, true)
        case "&":
            let previous = index > line.startIndex ? line[line.index(before: index)] : nil
            if previous == ">" || previous == "<" || following == ">" { return nil }
            return following == "&" ? (2, false) : (1, false)
        default:
            return nil
        }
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
            parts.append(TranscriptPhrase.plural(uses, "tool use"))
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
        return result.numLines.map { "Read \(TranscriptPhrase.plural($0, "line"))" }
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

extension ToolCall {
    /// Whether the call edits or writes the file ``argument`` names.
    package var editsFile: Bool {
        role == .fileWrite || ToolNames.editTools.contains(name)
    }
}
