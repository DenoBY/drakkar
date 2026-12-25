/// Options and environment variables of `claude` that Drakkar's launcher and its `claude` shim both use.
package enum ClaudeCommandLine {
    /// Adds a folder the agent may read and edit; takes several values.
    package static let addDirOption = "--add-dir"
    /// The MCP config files; takes several values, so an option after them ends the list.
    package static let mcpConfigOption = "--mcp-config"
    /// A folder of a plugin.
    package static let pluginDirOption = "--plugin-dir"
    /// The settings file of one session, over the user's and the project's.
    package static let settingsOption = "--settings"
    /// The permission mode of one session.
    package static let permissionModeOption = "--permission-mode"
    /// A rule of tools that run without asking, for one session.
    package static let allowedToolsOption = "--allowedTools"

    /// The value of `--permission-mode` for `mode`; `default`, the mode's older name, every version of `claude`
    /// accepts.
    package static func permissionModeArgument(_ mode: AgentPermissionMode) -> String {
        switch mode {
        case .manual: "default"
        case .acceptEdits: "acceptEdits"
        case .auto: "auto"
        case .dontAsk: "dontAsk"
        case .plan: "plan"
        case .bypassPermissions: "bypassPermissions"
        }
    }
    /// Makes `claude` read the `CLAUDE.md` of the folders added with `--add-dir`, which it skips by default.
    package static let additionalDirectoriesClaudeMD = "CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"
    /// Set by Claude Code in the commands it runs: a `claude` started there is not a pane's agent.
    package static let insideClaude = "CLAUDECODE"
    /// The rule of `permissions.allow` for Drakkar's MCP tools.
    package static let toolsPermission = "mcp__\(MCPProtocol.serverName)"
}

extension ClaudeCommandLine {
    /// The options of `claude` that start the session of `start`, without its prompt.
    package static func sessionArguments(for start: AgentStart) -> [String] {
        switch start {
        case .new(let id), .request(let id, _):
            id.map { ["--session-id", $0] } ?? []
        case .resume(let id):
            ["--resume", id]
        case .fork(let id, let newID):
            // Claude Code accepts --session-id next to --resume only together with --fork-session.
            ["--resume", id, "--fork-session"] + (newID.map { ["--session-id", $0] } ?? [])
        }
    }
}
