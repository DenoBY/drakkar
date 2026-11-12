#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The JSON output of Claude Code's `SessionStart` or `SubagentStart` command hook that adds context before the first
/// prompt, or of its `UserPromptSubmit` hook that adds it to a prompt, as both this Mac's hook server and a host's hook
/// listener answer it.
package enum ClaudeContextOutput {
    /// The output that adds `context` at `moment`.
    package static func json(_ context: String, at moment: AgentContextMoment) -> Data {
        let name =
            switch moment {
            case .sessionStart: "SessionStart"
            case .subagentStart: "SubagentStart"
            case .prompt: "UserPromptSubmit"
            }
        let output = Output(hookSpecificOutput: .init(hookEventName: name, additionalContext: context))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Only strings: encoding cannot fail.
        return (try? encoder.encode(output)) ?? Data()
    }

    private struct Output: Encodable {
        struct Specific: Encodable {
            let hookEventName: String
            let additionalContext: String
        }

        let hookSpecificOutput: Specific
    }
}
