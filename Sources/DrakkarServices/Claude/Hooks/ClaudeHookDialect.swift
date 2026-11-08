import DrakkarModel
import Foundation

/// Claude Code's hooks as the hook server reads them: the hook input JSON, the status line input and the
/// `hookSpecificOutput` replies.
package struct ClaudeHookDialect: AgentHookDialect {
    package typealias Translator = ClaudeHookTranslator

    package init() {}

    package func usage(statusLine body: Data) throws -> AgentUsage {
        try ClaudeStatusLineInput.usage(json: body)
    }

    /// The JSON output of a `SessionStart` or `SubagentStart` command hook that adds `context` before the
    /// first prompt.
    package func contextOutput(_ context: String, at moment: AgentContextMoment) -> Data {
        let name =
            switch moment {
            case .sessionStart: "SessionStart"
            case .subagentStart: "SubagentStart"
            }
        let output = SessionStartOutput(hookSpecificOutput: .init(hookEventName: name, additionalContext: context))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Only strings: encoding cannot fail.
        return (try? encoder.encode(output)) ?? Data()
    }

    package func editRefusal(for body: Data, scope: AgentEditScope) -> Data? {
        EditGuard.output(for: body, scope: scope)
    }

    private struct SessionStartOutput: Encodable {
        struct Specific: Encodable {
            let hookEventName: String
            let additionalContext: String
        }

        let hookSpecificOutput: Specific
    }
}

extension ClaudeHookTranslator: AgentHookTranslator {
    package static func read(_ body: Data, agentID: String?, receivedAt: Date) throws -> ClaudeHookEvent {
        var event = try ClaudeHookEvent(json: body, agentID: agentID)
        event.receivedAt = receivedAt
        return event
    }

    /// Context for `SessionStart` and `SubagentStart`, a check for a `PreToolUse` of a file-editing tool
    /// (``EditGuard``).
    package static func reply(to hook: ClaudeHookEvent) -> AgentHookReply {
        switch hook.name {
        case .sessionStart, .subagentStart: .context
        case .preToolUse where EditGuard.checks(hook): .editCheck
        default: .empty
        }
    }
}
