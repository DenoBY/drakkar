#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How Claude Code asks the checks of flow lines: the JSON its hooks post to `/flow` and read back.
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
package struct ClaudeFlowChecks: FlowCheckDialect {
    /// Name of every plugin built from a flow: a session loads one, so its skills are `/drakkar:<skill>` and its roles
    /// `drakkar:<role>` whatever the flow is called.
    package static let pluginName = "drakkar"

    /// The prefixes Claude Code refuses in the names of plugins' skills and agents.
    package static let reservedNames = ClaudeFlowPlugin.reservedNames

    package init() {}

    /// Reads a hook's JSON input leniently: a missing or mistyped field is `nil` (or `false`), unknown
    /// fields are ignored, so a newer Claude Code never breaks a check.
    package func checkInput(from body: Data) -> FlowCheckInput? {
        guard let object = (try? JSONDecoder().decode(JSONValue.self, from: body))?.objectValue,
            let name = object["hook_event_name"]?.stringValue,
            let moment = Self.moment(of: ClaudeHookEvent.Name(name))
        else { return nil }
        let tool = object["tool_input"]?.objectValue
        let prefix = "\(Self.pluginName):"
        // `agent_type` names the subagent that stops, `drakkar:<role>` for a role of the flow.
        let role = Self.text(object["agent_type"]).flatMap {
            $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil
        }
        return FlowCheckInput(
            moment: moment,
            sessionID: object["session_id"]?.stringValue ?? "",
            tool: Self.text(object["tool_name"]),
            file: Self.text(tool?["file_path"]),
            subagentRole: role,
            alreadyHeld: object["stop_hook_active"]?.boolValue ?? false
        )
    }

    package func reply(_ verdict: FlowVerdict, to input: FlowCheckInput) -> Data? {
        Self.output(verdict, at: input.moment, alreadyHeld: input.alreadyHeld)
    }

    package func toolMatches(_ tool: String?, tools: String) -> Bool {
        ClaudeToolFilters.matches(tool: tool, tools: tools)
    }

    package func handTo(role: String, message: String) -> FlowVerdict {
        Self.handTo(role: role, message: message, plugin: Self.pluginName)
    }

    /// Claude Code keeps hook context small, so longer rules are cut.
    package var rulesLimit: Int { 10_000 }

    /// Holds the finish and asks claude to hand the reply's changes to the role `role`.
    ///
    /// - Parameters:
    ///   - role: The role line's id; its subagent is `<plugin>:<role>`.
    ///   - message: What to ask the role, empty for nothing more.
    ///   - plugin: The plugin the role is in: `drakkar`, or the flow's slug in an exported plugin.
    /// - Returns: A block with the request to run the role.
    package static func handTo(role: String, message: String, plugin: String) -> FlowVerdict {
        let base = "Run the \(plugin):\(role) subagent on the changes in this reply, fix what it finds, then finish."
        let ask = message.trimming(.whitespacesAndNewlines)
        return .block(reason: ask.isEmpty ? base : "\(base) Ask it: \(ask)")
    }

    /// The hook's JSON output for `verdict` at `moment`.
    ///
    /// - Parameters:
    ///   - verdict: What the check says.
    ///   - moment: The moment the hook fired at.
    ///   - alreadyHeld: The hook's `stop_hook_active`.
    /// - Returns: The reply body, `nil` for an empty reply that changes nothing.
    package static func output(_ verdict: FlowVerdict, at moment: FlowCheckMoment, alreadyHeld: Bool) -> Data? {
        let name = event(of: moment).rawName
        switch (verdict, moment) {
        case (.proceed, _):
            return nil
        case (_, .beforeFinish), (_, .roleDone):
            guard !alreadyHeld else { return nil }
            if case .block(let reason) = verdict {
                return encode(["decision": "block", "reason": .string(reason)])
            }
            return context(verdict, event: name)
        case (.block(let reason), .beforeTool):
            return encode([
                "hookSpecificOutput": [
                    "hookEventName": .string(name),
                    "permissionDecision": "deny",
                    "permissionDecisionReason": .string(reason),
                ]
            ])
        case (.block(let reason), .afterTool), (.block(let reason), .afterToolFailure):
            return encode(["decision": "block", "reason": .string(reason)])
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
        return encode(["hookSpecificOutput": ["hookEventName": .string(event), "additionalContext": .string(text)]])
    }

    private static func encode(_ object: JSONValue) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Only strings in objects: encoding cannot fail.
        return try? encoder.encode(object)
    }

    private static func text(_ value: JSONValue?) -> String? {
        guard let string = value?.stringValue, !string.isEmpty else { return nil }
        return string
    }

    /// The hook event of `moment`.
    package static func event(of moment: FlowCheckMoment) -> ClaudeHookEvent.Name {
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
}
