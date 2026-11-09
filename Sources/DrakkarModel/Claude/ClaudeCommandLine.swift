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
    /// Makes `claude` read the `CLAUDE.md` of the folders added with `--add-dir`, which it skips by default.
    package static let additionalDirectoriesClaudeMD = "CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"
    /// Set by Claude Code in the commands it runs: a `claude` started there is not a pane's agent.
    package static let insideClaude = "CLAUDECODE"
    /// The rule of `permissions.allow` for Drakkar's MCP tools.
    package static let toolsPermission = "mcp__\(MCPProtocol.serverName)"
}
