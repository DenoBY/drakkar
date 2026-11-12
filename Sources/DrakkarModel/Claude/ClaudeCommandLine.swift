/// Options and environment variables of `claude` that Drakkar's launcher and its `claude` shim both use.
package enum ClaudeCommandLine {
    /// Hosts the agent's hooks reach without a proxy: Claude Code sends http hooks through `HTTPS_PROXY` unless
    /// loopback is excepted.
    package static let loopbackHosts = ["127.0.0.1", "localhost"]
    /// Adds a folder the agent may read and edit; takes several values.
    package static let addDirOption = "--add-dir"
    /// The MCP config files; takes several values, so an option after them ends the list.
    package static let mcpConfigOption = "--mcp-config"
    /// A folder of a plugin.
    package static let pluginDirOption = "--plugin-dir"
    /// The permission mode of one session.
    package static let permissionModeOption = "--permission-mode"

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

    /// Returns the user's proxy exceptions with `hosts` added, without duplicates.
    ///
    /// - Parameters:
    ///   - hosts: The hosts to add after the user's.
    ///   - values: The values of `NO_PROXY` and `no_proxy`, `nil` for one that is not set.
    /// - Returns: The exceptions, comma-separated.
    package static func noProxy(adding hosts: [String], to values: [String?]) -> String {
        var entries: [String] = []
        let existing = values.compactMap(\.self).flatMap { $0.split(separator: ",") }
        for entry in existing.map({ $0.trimming(.whitespaces) }) + hosts
        where !entry.isEmpty && !entries.contains(entry) {
            entries.append(entry)
        }
        return entries.joined(separator: ",")
    }
}

extension ClaudeCommandLine {
    /// The options of `claude` that start the session of `start`, without its prompt.
    package static func sessionArguments(for start: AgentSessionStart) -> [String] {
        switch start {
        case .new(let id), .request(let id, _):
            ["--session-id", id]
        case .resume(let id):
            ["--resume", id]
        case .fork(let id, let newID):
            // Claude Code accepts --session-id next to --resume only together with --fork-session.
            ["--resume", id, "--fork-session", "--session-id", newID]
        }
    }
}
