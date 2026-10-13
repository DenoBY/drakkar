import Foundation

/// One prompt of a transcript with what came of it, for the PROMPTS column of the Session screen.
package struct PromptOutline: Sendable, Hashable {
    package var text: String
    package var date: Date?
    /// What the turn did, such as `2 files · 1 commit`, `answer`, `plan` or `interrupted`.
    package var result: String
    /// True when the turn was interrupted or ended in an error: the result is shown in red.
    package var isProblem: Bool

    package init(text: String, date: Date?, result: String, isProblem: Bool) {
        self.text = text
        self.date = date
        self.result = result
        self.isProblem = isProblem
    }

    /// The prompts of `items` in order, each with the result of the items up to the next prompt.
    package static func outline(of items: [TranscriptItem]) -> [PromptOutline] {
        var outlines: [PromptOutline] = []
        var turn = Turn()
        var current: (text: String, date: Date?)?
        for item in items {
            if case .prompt(let text, let date) = item {
                if let current { outlines.append(turn.outline(text: current.text, date: current.date)) }
                current = (text, date)
                turn = Turn()
            } else if current != nil {
                turn.add(item)
            }
        }
        if let current { outlines.append(turn.outline(text: current.text, date: current.date)) }
        return outlines
    }

    /// What the items of one turn add up to.
    private struct Turn {
        var files: Set<String> = []
        var commits = 0
        var tools = 0
        var answers = 0
        var hasPlan = false
        var isInterrupted = false
        var hasError = false

        mutating func add(_ item: TranscriptItem) {
            switch item {
            case .edit(let edit):
                files.insert(edit.path)
            case .toolCall(let call):
                add(call)
            case .exploration(let exploration):
                tools += exploration.calls.count
            case .task(let task):
                if task.isError { hasError = true }
            case .answer:
                answers += 1
            case .interruption:
                isInterrupted = true
            case .notice(_, let isError):
                if isError { hasError = true }
            case .prompt, .attachment:
                break
            }
        }

        private mutating func add(_ call: ToolCall) {
            tools += 1
            switch call.name {
            case "ExitPlanMode":
                hasPlan = true
            case "Write" where call.state == .succeeded:
                files.insert(call.argument)
            case "Bash" where call.state == .succeeded && Self.isCommit(call.argument):
                commits += 1
            default:
                break
            }
        }

        /// `git commit …` anywhere in the command, as in `git add -A && git -c x=y commit -m …`.
        private static func isCommit(_ command: String) -> Bool {
            command.contains(/\bgit(\s+-c\s+\S+|\s+-\S+)*\s+commit\b/)
        }

        func outline(text: String, date: Date?) -> PromptOutline {
            if isInterrupted {
                return PromptOutline(text: text, date: date, result: "interrupted", isProblem: true)
            }
            var parts: [String] = []
            if !files.isEmpty { parts.append(TranscriptText.plural(files.count, "file")) }
            if commits > 0 { parts.append(TranscriptText.plural(commits, "commit")) }
            if parts.isEmpty {
                if hasPlan {
                    parts.append("plan")
                } else if tools > 0 {
                    parts.append(TranscriptText.plural(tools, "tool call"))
                } else if answers > 0 {
                    parts.append("answer")
                }
            }
            if hasError { parts.append("error") }
            let result = parts.isEmpty ? "no answer" : parts.joined(separator: " · ")
            return PromptOutline(text: text, date: date, result: result, isProblem: hasError)
        }
    }
}
