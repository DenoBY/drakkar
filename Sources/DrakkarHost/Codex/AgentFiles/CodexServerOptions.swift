import DrakkarModel

/// The settings every server of a Codex tab gets over the user's `config.toml`.
struct CodexServerOptions: Sendable, Hashable {
    /// A config with an event Codex does not know refuses to start: each of these is in 0.180.0.
    static let events = [
        "SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse",
        "PostModelRequest", "SubagentStart", "SubagentStop", "Stop", "Interrupt",
    ]
    /// Longer than the hook script waits for Drakkar.
    static let hookSeconds = 15
    /// The most Codex gives the hooks of an ending, with a warning in its window for more; it gives one second unasked.
    private static let endingSeconds = 3
    /// Codex cuts the answer of a hook at 10 000 bytes; `additionalContextLimit=0` turns that off.
    private static let contextEvents: Set<String> = ["SessionStart", "UserPromptSubmit", "SubagentStart"]
    /// About a quarter of a usual window; Codex itself stops at 32 KB, and tells in its window what it cut.
    static let projectDocumentBytes = 256 * 1024
    private static let endings: Set<String> = ["SessionEnd", "Interrupt"]

    var hookCommand: String
    var mcpURL: String
    var user: CodexUserConfig

    var hookRows: [String] {
        Self.events.map { event in
            let seconds = Self.endings.contains(event) ? Self.endingSeconds : Self.hookSeconds
            let handler =
                #"type="command",command=\#(CodexConfig.text(hookCommand)),timeout=\#(seconds)"#
                + (Self.contextEvents.contains(event) ? ",additionalContextLimit=0" : "")
            return "\(event)\t{hooks=[{\(handler)}]}"
        }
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
        let instructions =
            user.projectDocuments + [SharedAgentFiles.rules].filter { !user.projectDocuments.contains($0) }
        return CodexConfig.option("mcp_servers.\(MCPProtocol.serverName)", "{\(server.joined(separator: ","))}")
            + CodexConfig.option("project_doc_fallback_filenames", CodexConfig.list(instructions))
            + CodexConfig.option("features.omit_skill_descriptions", "false")
    }
}
