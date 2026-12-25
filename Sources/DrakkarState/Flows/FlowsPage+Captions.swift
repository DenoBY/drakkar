import DrakkarModel
import DrakkarServices
import Foundation

/// A row of properties on the right of Settings › Flows for the selected line.
package enum FlowPaneRow: Sendable, Hashable {
    /// What the line is, with the path of its file.
    case kind
    case when
    /// When a "when it fits" rule is read.
    case fitsWhen
    /// When a skill is loaded.
    case loadsWhen
    /// A command's time limit, or a tool check's Command / Reminder.
    case runs
    /// A finish check's Command / Hand to a role / Reminder.
    case does
    /// The role a finish check hands work to.
    case role
    case callItFor
    case model
    case access
    case event
    case matcher
    case set
}

/// The muted line under a control on the right of Settings › Flows.
package struct FlowCaption: Sendable, Hashable {
    /// A part of the line, joined to the next by ` · `.
    package struct Part: Sendable, Hashable {
        package var text: String
        /// True for the agent's own words (an event, tool names), shown monospaced.
        package var isTechnical: Bool

        package init(text: String, isTechnical: Bool) {
            self.text = text
            self.isTechnical = isTechnical
        }
    }

    package var parts: [Part]

    package init(parts: [Part]) {
        self.parts = parts
    }

    /// The line as plain text.
    package var text: String { parts.map(\.text).joined(separator: " · ") }

    /// A line of plain words.
    package static func words(_ text: String) -> FlowCaption {
        FlowCaption(parts: [Part(text: text, isTechnical: false)])
    }

    /// A line of the agent's own words.
    package static func technical(_ text: String) -> FlowCaption {
        FlowCaption(parts: [Part(text: text, isTechnical: true)])
    }
}

extension FlowsPage {
    /// What a line is, after Kind: `Rule`, `Check before finishing`.
    package static func kindLabel(of line: FlowLine) -> String {
        switch line.kind {
        case .rule: "Rule"
        case .ruleWhenFits: "Rule when it fits"
        case .skill: "Skill"
        case .role: "Role"
        case .roleDone: "Command when it finishes"
        case .messageCommand: "Command on each message"
        case .toolCheck: "Check before tool"
        case .finishCheck: "Check before finishing"
        case .rawHook: "Hook"
        case .plugin: "Plugin"
        }
    }

    /// The path of the line's file or skill folder in its flow's folder, after its kind:
    /// `planning/plan-gate.md`, `planning/plan/`.
    package static func path(of line: FlowLine, in flow: Flow) -> String {
        let path = flow.itemPath(of: line)
        if case .skill(let skill) = line.kind, skill.isFolder { return path + "/" }
        return path
    }

    /// How the agent sees the line, in its own words: `SessionStart · in context`,
    /// `Skill · drakkar:plan`, `PreToolUse · ExitPlanMode`; empty for a plugin.
    package static func technical(of line: FlowLine, dialect: any FlowDialect) -> String {
        switch line.kind {
        case .rule: "\(dialect.sessionStartEvent) · in context"
        case .ruleWhenFits: "read on demand"
        case .skill(let skill): "Skill · \(dialect.qualified(skill.name, in: dialect.flowPlugin))"
        case .role: "subagent · \(line.id)"
        case .roleDone(let done): "\(dialect.event(of: .roleDone)) · \(done.role)"
        case .messageCommand: dialect.event(of: .prompt)
        case .toolCheck(let check):
            check.tools.isEmpty
                ? dialect.event(of: check.timing.moment) : "\(dialect.event(of: check.timing.moment)) · \(check.tools)"
        case .finishCheck(let check):
            check.condition == .filesChanged
                ? "\(dialect.event(of: .beforeFinish)) · when files changed" : dialect.event(of: .beforeFinish)
        case .rawHook(let hook): hook.matcher.isEmpty ? hook.event : "\(hook.event) · \(hook.matcher)"
        case .plugin: ""
        }
    }

    /// How the agent sees a plugin's entry: `Skill · team-conventions:commits`.
    ///
    /// - Parameters:
    ///   - entry: The skill, agent or hook.
    ///   - plugin: The plugin's name, which the agent puts before its skills and agents.
    ///   - dialect: The agent's words.
    /// - Returns: Its kind and full name; a hook's event and matcher.
    package static func technical(of entry: FlowPluginEntry, plugin: String, dialect: any FlowDialect) -> String {
        switch entry.kind {
        case .skill: "Skill · \(dialect.qualified(entry.name, in: plugin))"
        case .role: "subagent · \(dialect.qualified(entry.name, in: plugin))"
        case .hook: entry.name
        }
    }

    /// Why `line` does not run though it is on, and what to change; `nil` for a line that can run.
    package static func retiredNote(of line: FlowLine, dialect: any FlowDialect) -> String? {
        let agent = dialect.agent.displayName
        return switch line.retiredSetting {
        case .filesChanged: "Doesn’t run: \(agent) has no “When files changed”. Choose Every reply to turn it on."
        case .handTo: "Doesn’t run: \(agent) can’t hand a reply to a role by itself. Choose Command or Reminder."
        case .blockOnce: "Doesn’t run: \(agent) has no “Block once”. Clear it, and each failure stops the agent."
        case nil: nil
        }
    }

    /// The property rows the right of the page shows for `line`, in order; none for a plugin.
    package static func paneRows(of line: FlowLine) -> [FlowPaneRow] {
        switch line.kind {
        case .rule: [.kind, .when, .set]
        case .ruleWhenFits: [.kind, .when, .fitsWhen, .set]
        case .skill: [.kind, .when, .loadsWhen, .set]
        case .role: [.kind, .callItFor, .model, .access, .set]
        // It is in the set of its role.
        case .roleDone: [.kind, .when, .runs]
        case .messageCommand, .toolCheck: [.kind, .when, .runs, .set]
        case .finishCheck(let check): [.kind, .when, .does] + finishRows(check.action) + [.set]
        case .rawHook: [.kind, .event, .matcher, .set]
        case .plugin: []
        }
    }

    private static func finishRows(_ action: FlowFinishCheck.Action) -> [FlowPaneRow] {
        switch action {
        case .command: [.runs]
        case .handTo: [.role]
        case .reminder: []
        }
    }

    /// The muted line under `row` of `line`; `nil` for a row without one.
    ///
    /// The set row's caption, `the set is off`, shows only for a line in a set that is off.
    package static func caption(
        for row: FlowPaneRow,
        of line: FlowLine,
        in flow: Flow,
        dialect: any FlowDialect
    ) -> FlowCaption? {
        switch row {
        case .when:
            return whenCaption(of: line, in: flow, dialect: dialect)
        case .runs:
            return runsCaption(of: line, in: flow).map(FlowCaption.words)
        case .set:
            guard let set = line.set, flow.set(set)?.enabled == false else { return nil }
            return .words("the set is off")
        case .kind, .fitsWhen, .loadsWhen, .model:
            return nil
        case .does, .role, .callItFor, .access, .event, .matcher:
            return fieldCaption(for: row, of: line, dialect: dialect)
        }
    }

    private static func whenCaption(of line: FlowLine, in flow: Flow, dialect: any FlowDialect) -> FlowCaption? {
        switch line.kind {
        case .toolCheck(let check):
            FlowCaption(parts: [
                .init(text: when(of: line, in: flow, dialect: dialect), isTechnical: false),
                .init(text: dialect.event(of: check.timing.moment), isTechnical: true),
            ])
        case .finishCheck:
            FlowCaption(parts: [
                .init(text: dialect.event(of: .beforeFinish), isTechnical: true),
                .init(text: "before the agent finishes a reply", isTechnical: false),
            ])
        case .rule, .ruleWhenFits, .skill, .roleDone, .messageCommand:
            .technical(technical(of: line, dialect: dialect))
        case .role, .rawHook, .plugin:
            nil
        }
    }

    /// The caption of a row only some kinds have.
    private static func fieldCaption(for row: FlowPaneRow, of line: FlowLine, dialect: any FlowDialect)
        -> FlowCaption?
    {
        switch (row, line.kind) {
        case (.callItFor, .role):
            return .technical(technical(of: line, dialect: dialect))
        case (.access, .role(let role)):
            return .words(
                role.access == .readOnly
                    ? "It reads and reports; it changes no files" : "It may change files in the tab’s folder"
            )
        case (.does, .finishCheck(let check)):
            guard case .reminder = check.action else { return nil }
            return .words("The agent gets this text when it wants to stop, once per reply")
        case (.role, .finishCheck):
            return .words("Runs on the changed files once per reply; the agent fixes what it finds")
        case (.event, .rawHook(let hook)):
            let parts = [dialect.eventPhrase(hook.event), "the JSON below goes to \(dialect.product) as is"]
                .compactMap { $0 }
            return FlowCaption(parts: parts.map { .init(text: $0, isTechnical: false) })
        case (.matcher, .rawHook):
            return .words("A tool name, auto or manual for compaction…; empty — always")
        default:
            return nil
        }
    }

    private static func runsCaption(of line: FlowLine, in flow: Flow) -> String? {
        switch line.kind {
        case .toolCheck(let check):
            if case .reminder = check.action {
                return "The agent gets this text before using the tool; nothing is stopped"
            }
            return "The tool call comes on stdin as JSON; exit 1 stops the agent"
        case .roleDone(let done):
            return "If it fails, the \(roleTitle(done.role, in: flow)) gets the output and keeps working"
        case .finishCheck(let check):
            guard case .command = check.action else { return nil }
            return "If it fails, the agent gets the output and keeps working"
        case .messageCommand:
            return "What it prints is added to your message for the agent"
        default:
            return nil
        }
    }

    // MARK: - Editor

    /// What the editor of an empty line shows in grey: `What the agent should always keep in mind`.
    package static func placeholder(of line: FlowLine) -> String {
        switch line.kind {
        case .rule: "What the agent should always keep in mind"
        case .ruleWhenFits: "What the agent should do in such tasks"
        case .skill: "# What the skill does"
        case .role: "Who it is and how it works"
        case .roleDone: "A shell command; a failure goes back to the role"
        case .messageCommand: "A shell command"
        case .toolCheck: "A shell command; exit 1 stops the agent"
        case .finishCheck: "A shell command; exit 1 sends the agent back"
        case .rawHook: #"{ "type": "command", "command": "" }"#
        case .plugin: ""
        }
    }

    /// The text of the line's own file the editor shows: the rule, a skill's `SKILL.md` body, a role's
    /// instructions, the command, reminder or message, the hook JSON; empty for a plugin.
    package static func editorText(of line: FlowLine) -> String {
        switch line.kind {
        case .rule(let text), .ruleWhenFits(_, let text): text
        case .skill(let skill): skill.body
        case .role(let role): role.instructions
        case .roleDone(let done): done.command
        case .messageCommand(let command): command.command
        case .toolCheck(let check): text(of: check.action)
        case .finishCheck(let check): text(of: check.action)
        case .rawHook(let hook): hook.handler
        case .plugin: ""
        }
    }

    /// Whether the line's own text reads as prose, with the Markdown preview in its editor.
    ///
    /// A reminder of a check is Markdown too, but a phrase: there is nothing to read in a preview.
    package static func hasMarkdownPreview(_ line: FlowLine) -> Bool {
        switch line.kind {
        case .rule, .ruleWhenFits, .skill, .role: true
        case .roleDone, .messageCommand, .toolCheck, .finishCheck, .rawHook, .plugin: false
        }
    }

    /// `line` with ``editorText(of:)`` replaced by `text`; a plugin line as it is.
    package static func replacingEditorText(of line: FlowLine, with text: String) -> FlowLine {
        var line = line
        switch line.kind {
        case .rule: line.kind = .rule(text: text)
        case .ruleWhenFits(let when, _): line.kind = .ruleWhenFits(when: when, text: text)
        case .skill(var skill):
            skill.body = text
            line.kind = .skill(skill)
        case .role(var role):
            role.instructions = text
            line.kind = .role(role)
        case .roleDone(var done):
            done.command = text
            line.kind = .roleDone(done)
        case .messageCommand(var command):
            command.command = text
            line.kind = .messageCommand(command)
        case .toolCheck(var check):
            check.action = replacing(check.action, with: text)
            line.kind = .toolCheck(check)
        case .finishCheck(var check):
            check.action = replacing(check.action, with: text)
            line.kind = .finishCheck(check)
        case .rawHook(var hook):
            hook.handler = text
            line.kind = .rawHook(hook)
        case .plugin:
            break
        }
        return line
    }

    private static func replacing(_ action: FlowCheckAction, with text: String) -> FlowCheckAction {
        switch action {
        case .command: .command(text)
        case .reminder: .reminder(text)
        }
    }

    private static func replacing(_ action: FlowFinishCheck.Action, with text: String) -> FlowFinishCheck.Action {
        switch action {
        case .command: .command(text)
        case .reminder: .reminder(text)
        case .handTo(let role, _): .handTo(role: role, message: text)
        }
    }

    /// The text of a file of a skill folder for the editor; `nil` when it can't be shown, not UTF-8
    /// or binary, so it is read only.
    package static func editorText(of file: FlowSkillFile) -> String? {
        guard !file.data.contains(0), let text = String(data: file.data, encoding: .utf8) else { return nil }
        return text
    }
}
