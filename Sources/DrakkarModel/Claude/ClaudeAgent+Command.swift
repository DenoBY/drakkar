#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension ClaudeAgent {
    /// `claude` with every start's `--settings`, resumes and forks included: the hooks live only in that file, never
    /// in the user's `~/.claude/settings.json`.
    ///
    /// The order is fixed: the session, `--model`, `--add-dir` for each folder, then the tools (a regular start's
    /// `--plugin-dir` for each plugin and `--mcp-config`; a clean start's `--permission-mode` and the MCP config with Drakkar's tools
    /// allowed; a session of an automation's own), the ``FirstFiles`` of the prompt to read, then `--settings`, and last `-- <prompt>`.
    package func command(for request: AgentCommandRequest) throws(AgentLaunchError) -> AgentCommand {
        guard let written = request.files.read(as: ClaudeLaunchFiles.self),
            let settings = request.profile == .regular ? written.settings : written.cleanSettings
        else { throw .filesMissing }
        var (tools, environment) = try Self.tools(
            for: request,
            mcpConfig: written.mcpConfig?.path(percentEncoded: false)
        )
        var folders = request.addedFolders
        if case .clean = request.profile { folders = [] }
        // `--add-dir` takes several values: each goes before another option, never before a prompt.
        var arguments = ClaudeCommandLine.sessionArguments(for: request.session)
        arguments += request.modelArgument.map { [ClaudeCommandLine.modelOption, $0] } ?? []
        arguments += folders.flatMap { [ClaudeCommandLine.addDirOption, $0] }
        // Claude asks before it reads a file outside its folders. Two slashes make a rule's path absolute.
        tools += FirstFiles.paths(in: request.session.prompt ?? "").flatMap {
            [ClaudeCommandLine.allowedToolsOption, "Read(/\($0))"]
        }
        tools += [ClaudeCommandLine.settingsOption, settings.path(percentEncoded: false)]
        arguments += tools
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

    private static func tools(
        for request: AgentCommandRequest,
        mcpConfig: String?
    ) throws(AgentLaunchError) -> (arguments: [String], environment: [String: String]) {
        switch request.profile {
        case .regular:
            // One value each; they also end the values of `--add-dir`.
            let plugins = request.flowFolders.flatMap { [ClaudeCommandLine.pluginDirOption, $0] }
            // `--mcp-config` takes several values too; `--settings` after it ends the list.
            return (plugins + (mcpConfig.map { [ClaudeCommandLine.mcpConfigOption, $0] } ?? []), [:])
        case .clean(let mode):
            let permissions = [ClaudeCommandLine.permissionModeOption, ClaudePermissionMode(mode).argument]
            guard let mcpConfig else { return (permissions, [:]) }
            // On the command line: the clean settings file also serves sessions of automations, where a connection
            // may go by the name of Drakkar's server.
            let mcp = [
                ClaudeCommandLine.mcpConfigOption, mcpConfig, ClaudeCommandLine.allowedToolsOption,
                ClaudeCommandLine.toolsPermission,
            ]
            return (permissions + mcp, [:])
        case .automationSession(let allowed, let own, let model):
            guard let files = own.read(as: ClaudeAutomationFiles.self) else { throw .filesMissing }
            let arguments = ClaudeHeadlessCommand.sessionArguments(tools: allowed, files: files, model: model)
            return (arguments, files.environment)
        }
    }

    package func newSessionID() -> String? { UUID().uuidString.lowercased() }

    package var sessionRenameNote: String? { "Claude Code shows it too (/rename)" }
}
