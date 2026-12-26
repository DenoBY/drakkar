#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension ClaudeAgent {
    /// `claude` with every start's `--settings`, resumes and forks included: the hooks live only in that file, never
    /// in the user's `~/.claude/settings.json`.
    ///
    /// The order is fixed: the session, `--add-dir` for each folder, then the tools (a regular start's
    /// `--plugin-dir` for each plugin and `--mcp-config`; a clean start's `--permission-mode` and the MCP config with Drakkar's tools
    /// allowed; a session of an automation's own), then `--settings`, and last `-- <prompt>`.
    package func command(for request: AgentCommandRequest) -> AgentCommand {
        var folders = request.addedFolders
        var tools: [String] = []
        var environment: [String: String] = [:]
        switch request.profile {
        case .regular:
            // One value each; they also end the values of `--add-dir`.
            tools += request.pluginFolders.flatMap { [ClaudeCommandLine.pluginDirOption, $0] }
            // `--mcp-config` takes several values too; `--settings` after it ends the list.
            if let mcp = request.mcpConfig { tools += [ClaudeCommandLine.mcpConfigOption, mcp] }
        case .clean(let mode):
            folders = []
            tools = [ClaudeCommandLine.permissionModeOption, ClaudeCommandLine.permissionModeArgument(mode)]
            // On the command line: the clean settings file also serves sessions of automations, where a connection
            // may go by the name of Drakkar's server.
            if let mcp = request.mcpConfig {
                tools += [
                    ClaudeCommandLine.mcpConfigOption, mcp, ClaudeCommandLine.allowedToolsOption,
                    ClaudeCommandLine.toolsPermission,
                ]
            }
        case .automationSession(let allowed, let files, let model):
            tools = ClaudeHeadlessCommand.sessionArguments(tools: allowed, files: files, model: model)
            environment = files.environment
        }
        // `--add-dir` takes several values: each goes before another option, never before a prompt.
        var arguments = ClaudeCommandLine.sessionArguments(for: request.session)
        arguments += folders.flatMap { [ClaudeCommandLine.addDirOption, $0] }
        arguments += tools + [ClaudeCommandLine.settingsOption, request.settings]
        // The prompt goes last, after `--`: Claude Code starts interactive and sends it.
        if let prompt = request.session.prompt { arguments += ["--", prompt] }
        environment[DrakkarEnvironment.agentID] = request.agentID
        environment[DrakkarEnvironment.token] = request.token
        environment[DrakkarEnvironment.hookURL] = request.hookURL
        // The folder a session of an automation reads is not one whose instructions it follows.
        if case .regular = request.profile, !folders.isEmpty {
            environment[ClaudeCommandLine.additionalDirectoriesClaudeMD] = "1"
        }
        return AgentCommand(arguments: arguments, environment: environment)
    }

    package func newSessionID() -> String? { UUID().uuidString.lowercased() }

    package var sessionRenameNote: String? { "Claude Code shows it too (/rename)" }
}
