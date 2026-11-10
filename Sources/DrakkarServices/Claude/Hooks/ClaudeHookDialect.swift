import DrakkarModel
import Foundation

/// Claude Code's hooks as the hook server answers them: the hook input JSON, the status line input and the
/// `hookSpecificOutput` replies.
package struct ClaudeHookDialect: AgentHookDialect {
    package init() {}

    package func usage(statusLine body: Data) throws -> AgentUsage {
        try ClaudeStatusLineInput.usage(json: body)
    }

    /// The JSON output of a `SessionStart` or `SubagentStart` command hook that adds `context` before the
    /// first prompt.
    package func contextOutput(_ context: String, at moment: AgentContextMoment) -> Data {
        ClaudeContextOutput.json(context, at: moment)
    }

}
