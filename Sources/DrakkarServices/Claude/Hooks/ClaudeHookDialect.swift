import DrakkarModel
import Foundation

/// Claude Code's status line input as the hook server reads it.
package struct ClaudeHookDialect: AgentHookDialect {
    package init() {}

    package func usage(statusLine body: Data) throws -> AgentUsage {
        try ClaudeStatusLineInput.usage(json: body)
    }
}
