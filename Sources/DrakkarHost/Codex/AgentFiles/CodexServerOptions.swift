import DrakkarModel

/// The settings every server of a Codex tab gets over the user's `config.toml`.
struct CodexServerOptions: Sendable, Hashable {
    /// A config with an event Codex does not know refuses to start: each of these is in 0.180.0.
    static let events = [
        "SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse",
        "PostModelRequest", "SubagentStart", "SubagentStop", "Stop", "Interrupt",
    ]
    /// Longer than the hook script waits for Drakkar, and named for all: Codex gives some events one second.
    static let hookSeconds = 15

    var hookCommand: String
    var mcpURL: String
    var user: CodexUserConfig

    var hooks: [String] {
        let handler = #"type="command",command=\#(CodexConfig.text(hookCommand)),timeout=\#(Self.hookSeconds)"#
        return Self.events.flatMap { CodexConfig.option("hooks.\($0)", "[{hooks=[{\(handler)}]}]") }
    }

    var others: [String] {
        let server = [
            "url=\(CodexConfig.text(mcpURL))",
            "http_headers=\(CodexConfig.table([HookHeader.agentKind: CodexConfig.text(AgentKind.codex.rawValue)]))",
            "env_http_headers="
                + CodexConfig.table([
                    HookHeader.token: CodexConfig.text(DrakkarEnvironment.token),
                    HookHeader.agent: CodexConfig.text(DrakkarEnvironment.agentID),
                ]),
            "tool_timeout_sec=\(HookLimits.standard.connectionCall.components.seconds)",
            #"default_tools_approval_mode="approve""#,
        ]
        let instructions = user.projectDocuments + ["CLAUDE.md"].filter { !user.projectDocuments.contains($0) }
        return CodexConfig.option("mcp_servers.\(MCPProtocol.serverName)", "{\(server.joined(separator: ","))}")
            + CodexConfig.option("project_doc_fallback_filenames", CodexConfig.list(instructions))
            + CodexConfig.option("features.omit_skill_descriptions", "false")
    }
}
