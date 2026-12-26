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
    package func command(for request: AgentCommandRequest) throws(AgentLaunchError) -> AgentCommand {
        guard let written = request.files.read(as: ClaudeLaunchFiles.self) else { throw .filesMissing }
        let mcpConfig = written.mcpConfig?.path(percentEncoded: false)
        var settings = written.settings
        if request.profile != .regular {
            guard let statusOnly = written.cleanSettings else { throw .filesMissing }
            settings = statusOnly
        }
        var folders = request.addedFolders
        var tools: [String] = []
        var environment: [String: String] = [:]
        switch request.profile {
        case .regular:
            // One value each; they also end the values of `--add-dir`.
            tools += request.flowFolders.flatMap { [ClaudeCommandLine.pluginDirOption, $0] }
            // `--mcp-config` takes several values too; `--settings` after it ends the list.
            if let mcpConfig { tools += [ClaudeCommandLine.mcpConfigOption, mcpConfig] }
        case .clean(let mode):
            folders = []
            tools = [ClaudeCommandLine.permissionModeOption, ClaudePermissionMode(mode).argument]
            // On the command line: the clean settings file also serves sessions of automations, where a connection
            // may go by the name of Drakkar's server.
            if let mcpConfig {
                tools += [
                    ClaudeCommandLine.mcpConfigOption, mcpConfig, ClaudeCommandLine.allowedToolsOption,
                    ClaudeCommandLine.toolsPermission,
                ]
            }
        case .automationSession(let allowed, let own, let model):
            guard let files = own.read(as: ClaudeAutomationFiles.self) else { throw .filesMissing }
            tools = ClaudeHeadlessCommand.sessionArguments(tools: allowed, files: files, model: model)
            environment = files.environment
        }
        // `--add-dir` takes several values: each goes before another option, never before a prompt.
        var arguments = ClaudeCommandLine.sessionArguments(for: request.session)
        arguments += folders.flatMap { [ClaudeCommandLine.addDirOption, $0] }
        arguments += tools + [ClaudeCommandLine.settingsOption, settings.path(percentEncoded: false)]
        // The prompt goes last, after `--`: Claude Code starts interactive and sends it.
        if let prompt = request.session.prompt { arguments += ["--", prompt] }
        environment[DrakkarEnvironment.agentID] = request.agentID
        environment[DrakkarEnvironment.token] = request.token
        environment[DrakkarEnvironment.hookURL] = request.hookURL
        // The folder a session of an automation reads is not one whose instructions it follows.
        if case .regular = request.profile, !folders.isEmpty {
            environment[ClaudeCommandLine.additionalDirectoriesClaudeMD] = "1"
        }
        if let workspace = request.movedWorkspace {
            environment[ClaudeCommandLine.projectFolderName] = ProjectFolderName.workspace(workspace)
        }
        return AgentCommand(arguments: arguments, environment: environment)
    }

    package func newSessionID() -> String? { UUID().uuidString.lowercased() }

    package var sessionRenameNote: String? { "Claude Code shows it too (/rename)" }
}
