#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One prompt of a transcript with what came of it, for the PROMPTS column of the Session screen.
package struct PromptOutline: Sendable, Hashable {
    package var text: String
    package var date: Date?
    /// What the turn did, such as `2 files · 1 commit`, `answer` or `plan`; empty when interrupted.
    package var result: String
    /// What went wrong, shown in red after the result: `interrupted` or `error`.
    package var problem: String?

    package init(text: String, date: Date?, result: String, problem: String? = nil) {
        self.text = text
        self.date = date
        self.result = result
        self.problem = problem
    }

    /// The prompts of `items` in order, each with the result of the items up to the next prompt.
    package static func outline(of items: [TranscriptItem]) -> [PromptOutline] {
        var outlines: [PromptOutline] = []
        var turn = Turn()
        var current: (text: String, date: Date?)?
        for item in items {
            if case .prompt(let typed, let date, _) = item {
                let text = typed.isEmpty ? TranscriptPhrase.pastedText : typed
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
            case .prompt, .attachment, .tasks, .peerMessage, .recap:
                break
            }
        }

        private mutating func add(_ call: ToolCall) {
            tools += 1
            switch call.role {
            case .plan:
                hasPlan = true
            case .fileWrite where call.state == .succeeded:
                files.insert(call.argument)
            case .shell where call.state == .succeeded && Self.isCommit(call.argument):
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
            var parts: [String] = []
            if !files.isEmpty { parts.append(TranscriptPhrase.plural(files.count, "file")) }
            if commits > 0 { parts.append(TranscriptPhrase.plural(commits, "commit")) }
            if isInterrupted {
                // What was done before Esc still counts; what was on the way to it does not.
                return PromptOutline(
                    text: text,
                    date: date,
                    result: parts.joined(separator: " · "),
                    problem: "interrupted"
                )
            }
            if parts.isEmpty {
                // Reads and searches before an answer are the way to it, not the result.
                if hasPlan {
                    parts.append("plan")
                } else if answers > 0 {
                    parts.append("answer")
                } else if tools > 0 {
                    parts.append(TranscriptPhrase.plural(tools, "tool call"))
                } else if !hasError {
                    parts.append("no answer")
                }
            }
            return PromptOutline(
                text: text,
                date: date,
                result: parts.joined(separator: " · "),
                problem: hasError ? "error" : nil
            )
        }
    }
}
