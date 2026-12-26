#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How Claude Code loads flows.
package struct ClaudeFlowDialect: FlowDialect {
    package init() {}

    /// Claude Code keeps hook context small, so longer rules are cut.
    package var rulesLimit: Int? { 10_000 }

    package func files(of flow: Flow, log: DrakkarLog?) -> [String: FlowPluginFile] {
        ClaudeFlowPlugin.files(of: flow, log: log)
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

    package func runs(of line: FlowLine) -> [String] {
        line.agent == nil || line.agent == .claude ? ClaudeRunningMarkdown.runs(in: line.text) : []
    }
}
