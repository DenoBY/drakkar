import DrakkarModel
import Foundation

/// How Claude Code runs flows: the JSON its hooks post to `/flow` and read back, the commands its
/// skills run as they load, and its words for Settings › Flows.
///
/// Hook output shapes, checked against https://code.claude.com/docs/en/hooks (Claude Code 2.1.301):
///
/// - `Stop`, `SubagentStop`: `{"decision": "block", "reason": …}` keeps claude going with the reason;
///   context goes to `hookSpecificOutput.additionalContext`, which also continues the conversation.
///   Neither is sent when `stop_hook_active` is true, so a check holds claude at most once.
/// - `PreToolUse`: `hookSpecificOutput.permissionDecision: "deny"` with `permissionDecisionReason`
///   (the top-level `decision` is deprecated there).
/// - `PostToolUse`, `PostToolUseFailure`: `{"decision": "block", "reason": …}`.
/// - `UserPromptSubmit`: only `hookSpecificOutput.additionalContext`; Drakkar never blocks the
///   user's own prompt, so a block becomes context.
package struct ClaudeFlowDialect: FlowDialect {
    package init() {}

    // MARK: - Checks

    /// Reads a hook's JSON input leniently: a missing or mistyped field is `nil` (or `false`), unknown
    /// fields are ignored, so a newer Claude Code never breaks a check.
    package func checkInput(from body: Data) -> FlowCheckInput? {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
            let name = object["hook_event_name"] as? String,
            let moment = Self.moment(of: ClaudeHookEvent.Name(name))
        else { return nil }
        let tool = object["tool_input"] as? [String: Any]
        let prefix = "\(FlowPluginWriter.pluginName):"
        // `agent_type` names the subagent that stops, `drakkar:<role>` for a role of the flow.
        let role = Self.text(object["agent_type"]).flatMap {
            $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil
        }
        return FlowCheckInput(
            moment: moment,
            sessionID: object["session_id"] as? String ?? "",
            tool: Self.text(object["tool_name"]),
            file: Self.text(tool?["file_path"]),
            subagentRole: role,
            alreadyHeld: object["stop_hook_active"] as? Bool ?? false
        )
    }

    package func reply(_ verdict: FlowVerdict, to input: FlowCheckInput) -> Data? {
        Self.output(verdict, at: input.moment, alreadyHeld: input.alreadyHeld)
    }

    package func toolMatches(_ tool: String?, tools: String) -> Bool {
        FlowHooks.matches(tool: tool, tools: tools)
    }

    package func handTo(role: String, message: String) -> FlowVerdict {
        Self.handTo(role: role, message: message, plugin: FlowPluginWriter.pluginName)
    }

    /// Claude Code keeps hook context small, so longer rules are cut.
    package var rulesLimit: Int { 10_000 }

    package var reservedNames: [String] { Self.reservedNames }

    /// The prefixes Claude Code refuses in the names of plugins' skills and agents.
    static let reservedNames = ["claude", "anthropic"]

    /// Each ` ```! ` block and `` !`command` `` Claude Code runs as it loads a skill.
    package func loadCommands(in text: String) -> [String] {
        ClaudeSkillMarkdown.commands(in: text)
    }

    /// Holds the finish and asks claude to hand the reply's changes to the role `role`.
    ///
    /// - Parameters:
    ///   - role: The role line's id; its subagent is `<plugin>:<role>`.
    ///   - message: What to ask the role, empty for nothing more.
    ///   - plugin: The plugin the role is in: `drakkar`, or the flow's slug in an exported plugin.
    /// - Returns: A block with the request to run the role.
    static func handTo(role: String, message: String, plugin: String) -> FlowVerdict {
        let base = "Run the \(plugin):\(role) subagent on the changes in this reply, fix what it finds, then finish."
        let ask = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return .block(reason: ask.isEmpty ? base : "\(base) Ask it: \(ask)")
    }

    /// The hook's JSON output for `verdict` at `moment`.
    ///
    /// - Parameters:
    ///   - verdict: What the check says.
    ///   - moment: The moment the hook fired at.
    ///   - alreadyHeld: The hook's `stop_hook_active`.
    /// - Returns: The reply body, `nil` for an empty reply that changes nothing.
    static func output(_ verdict: FlowVerdict, at moment: FlowCheckMoment, alreadyHeld: Bool) -> Data? {
        let name = event(of: moment).rawName
        switch (verdict, moment) {
        case (.proceed, _):
            return nil
        case (_, .beforeFinish), (_, .roleDone):
            guard !alreadyHeld else { return nil }
            if case .block(let reason) = verdict {
                return encode(["decision": "block", "reason": reason])
            }
            return context(verdict, event: name)
        case (.block(let reason), .beforeTool):
            return encode([
                "hookSpecificOutput": [
                    "hookEventName": name,
                    "permissionDecision": "deny",
                    "permissionDecisionReason": reason,
                ]
            ])
        case (.block(let reason), .afterTool), (.block(let reason), .afterToolFailure):
            return encode(["decision": "block", "reason": reason])
        case (_, .prompt), (.context, .beforeTool), (.context, .afterTool), (.context, .afterToolFailure):
            return context(verdict, event: name)
        }
    }

    /// `hookSpecificOutput.additionalContext` with the text of a block or a context.
    private static func context(_ verdict: FlowVerdict, event: String) -> Data? {
        let text: String
        switch verdict {
        case .proceed: return nil
        case .block(let reason): text = reason
        case .context(let context): text = context
        }
        return encode(["hookSpecificOutput": ["hookEventName": event, "additionalContext": text]])
    }

    private static func encode(_ object: [String: Any]) -> Data? {
        // Only strings in dictionaries: serialization cannot fail.
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    /// The hook event of `moment`.
    static func event(of moment: FlowCheckMoment) -> ClaudeHookEvent.Name {
        switch moment {
        case .beforeTool: .preToolUse
        case .afterTool: .postToolUse
        case .afterToolFailure: .postToolUseFailure
        case .prompt: .userPromptSubmit
        case .beforeFinish: .stop
        case .roleDone: .subagentStop
        }
    }

    /// The moment of a hook event, `nil` for an event no flow line runs at.
    private static func moment(of event: ClaudeHookEvent.Name) -> FlowCheckMoment? {
        FlowCheckMoment.allCases.first { Self.event(of: $0) == event }
    }

    // MARK: - Words

    package var agent: AgentKind { .claude }
    package var product: String { "Claude Code" }
    package var pluginKind: String { "Claude plugin" }
    package var pluginManifest: String { ".claude-plugin/plugin.json" }
    package var homeFolder: String { "~/.claude" }
    package var flowPlugin: String { FlowPluginWriter.pluginName }

    package func qualified(_ name: String, in plugin: String) -> String {
        "\(plugin):\(name)"
    }

    package func event(of moment: FlowCheckMoment) -> String {
        Self.event(of: moment).rawName
    }

    package var sessionStartEvent: String { "SessionStart" }

    package var hookEvents: [String] {
        [
            "SessionStart", "UserPromptSubmit", "UserPromptExpansion", "PreToolUse", "PermissionRequest",
            "PermissionDenied", "PostToolUse", "PostToolUseFailure", "PostToolBatch", "Notification", "SubagentStart",
            "SubagentStop", "Stop", "StopFailure", "PreCompact", "PostCompact", "InstructionsLoaded", "ConfigChange",
            "CwdChanged", "FileChanged", "PreModelSwitch", "PostModelSwitch", "TaskCreated", "TaskCompleted",
            "TeammateIdle", "Elicitation", "ElicitationResult", "WorktreeCreate", "WorktreeRemove", "SessionEnd",
        ]
    }

    package var ownEvents: Set<String> { ["WorktreeCreate", "WorktreeRemove"] }

    package func eventPhrase(_ event: String) -> String? {
        switch event {
        case "SessionStart": "at session start"
        case "SessionEnd": "at session end"
        case "UserPromptSubmit": "on each message"
        case "PreToolUse": "before a tool"
        case "PostToolUse": "after a tool"
        case "Stop": "before finishing a reply"
        case "SubagentStop": "when a subagent finishes"
        case "PreCompact": "before compaction"
        case "Notification": "on a notification"
        default: nil
        }
    }

    package func toolWord(_ tool: String) -> String? {
        switch tool {
        case "ExitPlanMode": "approving a plan"
        case "EnterPlanMode": "entering plan mode"
        case "Edit", "Write", "MultiEdit", "NotebookEdit": "editing files"
        case "Bash": "running a command"
        case "Read": "reading a file"
        case "Glob", "Grep": "searching files"
        case "WebFetch", "WebSearch": "going to the web"
        case "Task", "Agent": "handing work to a subagent"
        case "TodoWrite": "updating the task list"
        default: nil
        }
    }

    package var shellTool: String { "Bash" }
    package var planApprovalTool: String { "ExitPlanMode" }

    package func splitToolPattern(_ text: String) -> (tool: String, pattern: String)? {
        FlowHooks.splitPattern(text).map { (tool: $0.0, pattern: $0.1) }
    }
}
