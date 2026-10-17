import DrakkarCore

/// The words around a field of an open line: one line under it, the rest in its tooltip.
package struct FlowFieldWords: Sendable, Hashable {
    /// One line under the field; `nil` for none.
    package var hint: String?
    /// The field's tooltip; `nil` for none.
    package var help: String?

    package init(hint: String? = nil, help: String? = nil) {
        self.hint = hint
        self.help = help
    }
}

/// A field of an open line whose words depend on the line.
package enum FlowLineField: Sendable, Hashable {
    /// The tools of a tool check.
    case tools
    /// The command of a role-done line, a message command or a check.
    case command
    /// The text of a check's reminder.
    case reminder
    case timeLimit
    /// The role a finish check hands work to.
    case role
    /// The event of a raw hook.
    case event
    /// The matcher of a raw hook.
    case matcher
    /// The handler JSON of a raw hook.
    case hook
    /// The files of a skill folder.
    case files
    case set
}

/// A choice of a tool check's When menu.
package struct FlowTimingChoice: Sendable, Hashable, Identifiable {
    package var timing: FlowToolCheck.Timing
    /// `Before`, `After` or `After a failure`.
    package var label: String
    /// What the check does at that moment, under the label.
    package var detail: String

    package var id: String { timing.rawValue }
}

extension FlowsPage {
    /// The words around `field` of the open `line`; empty for a field the line does not have.
    package static func words(for field: FlowLineField, of line: FlowLine, in flow: Flow) -> FlowFieldWords {
        switch field {
        case .tools:
            guard case .toolCheck(let check) = line.kind else { return FlowFieldWords() }
            return FlowFieldWords(
                hint: toolsHint(check.tools),
                help: "Claude’s tool names, comma-separated, such as Edit, Write or Bash: git commit*"
            )
        case .command:
            return commandWords(of: line, in: flow)
        case .reminder:
            return FlowFieldWords(hint: reminderHint(of: line))
        case .timeLimit:
            return FlowFieldWords(hint: timeLimitHint(of: line))
        case .role, .event, .matcher, .hook, .files, .set:
            return fixedWords(for: field)
        }
    }

    /// The words of a field that read the same on every line.
    private static func fixedWords(for field: FlowLineField) -> FlowFieldWords {
        switch field {
        case .tools, .command, .reminder, .timeLimit:
            return FlowFieldWords()
        case .role:
            return FlowFieldWords(
                hint: "Runs on the changed files once per reply; claude fixes what it finds.",
                help: "When claude wants to stop and files changed."
            )
        case .event:
            return FlowFieldWords(
                hint: "Drakkar’s own events are marked: a hook there would fight Drakkar.",
                help: "Any Claude Code hook event."
            )
        case .matcher:
            return FlowFieldWords(
                hint: "A tool name, auto or manual for compaction…; empty — always.",
                help: "What the event is filtered on."
            )
        case .hook:
            return FlowFieldWords(
                hint: "Drakkar passes it to Claude Code as it is.",
                help: "As in Claude Code settings: command, http, mcp_tool, prompt or agent."
            )
        case .files:
            return FlowFieldWords(
                hint: "Claude may use the files next to SKILL.md.",
                help: "A skill folder: claude reads SKILL.md when the task fits."
            )
        case .set:
            return FlowFieldWords(help: "None — the line sits in its group; a set — it moves there.")
        }
    }

    /// The choices of a tool check's When menu, each saying what a check with `action` does then.
    package static func timingChoices(for action: FlowCheckAction) -> [FlowTimingChoice] {
        let isCommand = if case .command = action { true } else { false }
        return FlowToolCheck.Timing.allCases.map { timing in
            let (label, detail) =
                switch timing {
                case .before:
                    (
                        "Before",
                        isCommand
                            ? "claude can’t use the tool until this passes" : "claude gets it before using the tool"
                    )
                case .after:
                    (
                        "After",
                        isCommand
                            ? "runs once the tool is done; claude sees a failure"
                            : "claude gets it once the tool is done"
                    )
                case .afterFailure:
                    (
                        "After a failure",
                        isCommand ? "runs only when the tool failed" : "claude gets it when the tool failed"
                    )
                }
            return FlowTimingChoice(timing: timing, label: label, detail: detail)
        }
    }

    /// `Editing files · empty — every tool`; `Every tool` for none.
    private static func toolsHint(_ tools: String) -> String {
        guard !tools.trimmingCharacters(in: .whitespaces).isEmpty else { return "Every tool" }
        let words = toolWords(tools)
        return words.prefix(1).uppercased() + words.dropFirst() + " · empty — every tool"
    }

    private static func commandWords(of line: FlowLine, in flow: Flow) -> FlowFieldWords {
        switch line.kind {
        case .toolCheck(let check):
            let hint =
                switch check.timing {
                case .before: "If it fails, claude can’t go on and sees what it printed."
                case .after: "$FILE is the edited file. If it fails, claude sees what it printed."
                case .afterFailure: "Runs when the tool failed; claude sees what it printed."
                }
            return FlowFieldWords(hint: hint, help: "Runs in the tab’s folder; the tool call comes on stdin as JSON.")
        case .roleDone(let done):
            let role = roleTitle(done.role, in: flow)
            return FlowFieldWords(
                hint: "If it fails, the \(role) gets the output and keeps working.",
                help:
                    "Runs in the tab’s folder when the \(role) reports back, so claude only sees a report that builds."
            )
        case .messageCommand:
            return FlowFieldWords(
                hint: "What it prints is added to your message for claude.",
                help: "Runs in the tab’s folder when you send a message; you never see it in the prompt."
            )
        case .finishCheck:
            return FlowFieldWords(
                hint: "If it fails, claude gets the output and keeps working.",
                help: "Runs in the tab’s folder when claude wants to stop."
            )
        case .rule, .ruleWhenFits, .skill, .role, .rawHook, .plugin:
            return FlowFieldWords()
        }
    }

    private static func reminderHint(of line: FlowLine) -> String? {
        switch line.kind {
        case .toolCheck(let check):
            switch check.timing {
            case .before: "Claude gets this before using the tool; nothing is stopped."
            case .after: "Claude gets this once the tool is done."
            case .afterFailure: "Claude gets this when the tool failed."
            }
        case .finishCheck: "Claude gets this when it wants to stop, once per reply."
        default: nil
        }
    }

    private static func timeLimitHint(of line: FlowLine) -> String? {
        switch line.kind {
        case .toolCheck, .finishCheck, .roleDone: "Stopped after this; counts as a failure."
        case .messageCommand: "Stopped after this; claude is told it timed out."
        default: nil
        }
    }
}
