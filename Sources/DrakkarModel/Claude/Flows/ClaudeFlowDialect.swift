#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How Claude Code loads flows.
package struct ClaudeFlowDialect: FlowDialect {
    package init() {}

    package var agent: AgentKind { .claude }

    /// Claude Code keeps hook context small, so longer rules are cut.
    package var rulesLimit: Int { 10_000 }

    /// `systemMessage` is shown to the user and decides nothing.
    package func hookNotice(_ text: String) -> Data? {
        try? JSONEncoder().encode(["systemMessage": text])
    }

    /// The prefixes Claude Code refuses in the names of plugins' skills and agents.
    package var reservedNames: [String] { ClaudeFlowPlugin.reservedNames }

    package func hookFolder(_ name: String) -> String {
        "${CLAUDE_PLUGIN_ROOT}/hooks/\(name)"
    }

    /// Each ` ```! ` block and `` !`command` `` Claude Code runs as it loads a skill.
    package func loadCommands(in text: String) -> [String] {
        ClaudeLoadCommands.commands(in: text)
    }

    package func runs(inFile text: String) -> [String] {
        ClaudeRunningMarkdown.runs(in: text)
    }
}
