import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The files a server's agents start with and where their hooks reach the host, as its daemon wrote them for the port
/// it listens on.
package struct AgentLaunchFiles: Sendable, Hashable {
    /// Where the hooks post, `http://127.0.0.1:<port>/hook`.
    package var hookURL: String
    /// The token every hook and tool call carries.
    package var token: String
    /// The file of `claude --settings`.
    package var settings: URL
    /// The file of `claude --mcp-config`; `nil` starts the agents without Drakkar's tools.
    package var mcpConfig: URL?
    /// The file of `claude --settings` of a clean start, which only reports status; `nil` refuses clean starts.
    package var cleanSettings: URL?

    package init(hookURL: String, token: String, settings: URL, mcpConfig: URL?, cleanSettings: URL? = nil) {
        self.hookURL = hookURL
        self.token = token
        self.settings = settings
        self.mcpConfig = mcpConfig
        self.cleanSettings = cleanSettings
    }
}

/// Writes a server's agent files for its hook port, `env` in their settings over the project's and the user's: the
/// proxy the client gave, else the exceptions that keep the hooks out of any other.
package typealias AgentFilesWriter = @Sendable (_ env: [String: String]) throws(AgentFileFailure) -> AgentLaunchFiles

/// The terminal of an agent a server's host launches itself (`agent.run`): its own Claude Code, the files of its hook
/// port, the project's flow plugins and an environment built from nothing, as the Mac's launcher starts its agents.
enum HostAgentLaunch {
    /// What one start needs beside the client's params.
    struct Parts {
        /// The host's Claude Code.
        var program: URL
        var files: AgentLaunchFiles
        /// The project's folder of flow plugins, `nil` for none.
        var pluginFolder: String?
        /// The environment of the host's Claude Code: its config folder, sign-in, and the host's own proxy when the
        /// client gave none (`ClaudeSetup`).
        var environment: [String: String]
        /// True when the session to resume lies in the folder named after the workspace's id, where a move put it.
        var sessionByWorkspaceID: Bool
        /// What a session of an automation goes on with, for ``AgentRunProfile/automationSession(item:)``.
        var automationSession: AutomationSessionLaunch?
    }

    /// The terminal that runs the agent of `params`.
    ///
    /// A clean start (``AgentRunProfile/clean(permissionMode:)``) gets the settings that only report its status, its
    /// permission mode, and Drakkar's tools allowed on the command line, as the Mac's launcher starts one; no flows and
    /// no folders besides its own.
    ///
    /// - Parameters:
    ///   - params: What the client asked.
    ///   - parts: What the host adds: for a clean start, its settings among the files.
    /// - Returns: The terminal.
    static func terminal(for params: AgentRunParams, parts: Parts) -> TerminalOpenParams {
        if let session = parts.automationSession, let settings = parts.files.cleanSettings {
            return terminal(for: params, session: session, settings: settings, parts: parts)
        }
        var cleanMode: AgentPermissionMode?
        if case .clean(let mode) = params.profile { cleanMode = mode }
        let added = cleanMode == nil ? params.placement.workspace?.addedFolders ?? [] : []
        // `--add-dir` takes several values, and so does `--mcp-config`: an option after each ends its list.
        var arguments = ClaudeCommandLine.sessionArguments(for: params.session)
        arguments += added.flatMap { [ClaudeCommandLine.addDirOption, $0] }
        var settings = parts.files.settings
        if let mode = cleanMode, let clean = parts.files.cleanSettings {
            settings = clean
            arguments += [ClaudeCommandLine.permissionModeOption, ClaudeCommandLine.permissionModeArgument(mode)]
            if let mcp = parts.files.mcpConfig {
                arguments += [
                    ClaudeCommandLine.mcpConfigOption, mcp.path(percentEncoded: false), allowedToolsOption,
                    ClaudeCommandLine.toolsPermission,
                ]
            }
        } else {
            if let plugins = parts.pluginFolder { arguments += [ClaudeCommandLine.pluginDirOption, plugins] }
            if let mcp = parts.files.mcpConfig {
                arguments += [ClaudeCommandLine.mcpConfigOption, mcp.path(percentEncoded: false)]
            }
        }
        arguments += ["--settings", settings.path(percentEncoded: false)]
        // The prompt goes last, after `--`: Claude Code starts interactive and sends it.
        if let prompt = params.session.prompt { arguments += ["--", prompt] }
        var environment = parts.environment.merging(params.environment) { _, workspace in workspace }
        environment[DrakkarEnvironment.agentID] = params.placement.agentID
        environment[DrakkarEnvironment.token] = parts.files.token
        environment[DrakkarEnvironment.hookURL] = parts.files.hookURL
        if !added.isEmpty { environment[ClaudeCommandLine.additionalDirectoriesClaudeMD] = "1" }
        if parts.sessionByWorkspaceID, let id = params.placement.workspace?.id.flatMap(UUID.init(uuidString:)) {
            environment[projectFolderVariable] = ProjectFolderName.workspace(id)
        }
        let command = [parts.program.path(percentEncoded: false)] + arguments
        return TerminalOpenParams(
            cwd: params.cwd,
            command: command,
            commandLine: command.map(ShellQuote.word).joined(separator: " "),
            environment: environment,
            size: params.size,
            placement: params.placement
        )
    }

    /// The terminal of a session of an automation.
    ///
    /// It has its run's tools, servers, skills and model, the project to read, the settings that only report its
    /// status, and no sandbox: the user approves its commands. Its folder's
    /// instructions are not the agent's to follow, so the project's `CLAUDE.md` stays out too.
    private static func terminal(
        for params: AgentRunParams,
        session: AutomationSessionLaunch,
        settings: URL,
        parts: Parts
    ) -> TerminalOpenParams {
        var arguments = ClaudeCommandLine.sessionArguments(for: params.session)
        if let project = session.project { arguments += [ClaudeCommandLine.addDirOption, project] }
        arguments += ClaudeHeadlessCommand.sessionArguments(
            tools: session.tools,
            files: session.files,
            model: session.model
        )
        arguments += ["--settings", settings.path(percentEncoded: false)]
        // The secrets turned on for the automation, under everything the launch sets itself.
        var environment = session.secrets.filter { !$0.key.hasPrefix("DRAKKAR_") }
            .merging(parts.environment) { _, setup in setup }
        environment[DrakkarEnvironment.agentID] = params.placement.agentID
        environment[DrakkarEnvironment.token] = parts.files.token
        environment[DrakkarEnvironment.hookURL] = parts.files.hookURL
        let command = [parts.program.path(percentEncoded: false)] + arguments
        return TerminalOpenParams(
            cwd: session.folder,
            command: command,
            commandLine: command.map(ShellQuote.word).joined(separator: " "),
            environment: environment,
            size: params.size,
            placement: params.placement
        )
    }

    /// Names the folder of the agent's sessions in its config folder, instead of its working folder's path.
    static let projectFolderVariable = "CLAUDE_CODE_PROJECT_DIR_NAME"

    /// The option that lets tools run without asking, for one session.
    static let allowedToolsOption = "--allowedTools"
}

extension HostEngine {
    /// Gives the engine the files its agents start with, written for the hook port its daemon listens on now.
    package func useAgentFiles(_ files: AgentLaunchFiles) {
        agentFiles = files
        agentFilesWriter = nil
    }

    /// Writes the files its agents start with by `write`, the proxy the client gave in their settings, and writes them
    /// again when that proxy changes.
    ///
    /// - Throws: ``AgentFileFailure`` when the settings file cannot be written.
    package func useAgentFiles(writing write: @escaping AgentFilesWriter) throws(AgentFileFailure) {
        let env = claudeSetup?.agentSettingsEnvironment() ?? [:]
        agentFiles = try write(env)
        agentFilesEnvironment = env
        agentFilesWriter = write
    }

    /// The agents' files with the proxy the client gave now, written again when it changed since: a proxy given to
    /// another machine of the same home, which shares its secrets, too.
    ///
    /// - Throws: `internal` when they cannot be written: the files before would start the agent with the proxy before.
    private func currentAgentFiles(_ files: AgentLaunchFiles, setup: ClaudeSetup) throws(HostError) -> AgentLaunchFiles
    {
        let env = setup.agentSettingsEnvironment()
        guard let write = agentFilesWriter, env != agentFilesEnvironment else { return files }
        do {
            let written = try write(env)
            agentFiles = written
            agentFilesEnvironment = env
            return written
        } catch {
            platform.log.error("The agents' settings file cannot be written", detail: error.path)
            throw .internal
        }
    }

    /// The terminal of the agent `params` asks the host to launch.
    ///
    /// A clean start in the Scratch folder (``ClaudeSetupFolders/scratch``) makes the folder first.
    ///
    /// - Throws: `refused(.notOnThisMachine)` on a host that launches no agents of its own, such as this Mac's, or
    ///   before its hooks listen; `claude(.notInstalled)` before its Claude Code is installed; `internal` for a clean
    ///   start without its settings, which would bring the agent the regular ones, a Scratch folder the disk did
    ///   not make, and settings that could not be written for a new proxy.
    func agentTerminal(for params: AgentRunParams) async throws(HostError) -> TerminalOpenParams {
        guard let claudeSetup, let given = agentFiles, adapters.launched(params.agent) != nil else {
            throw .refused(.notOnThisMachine)
        }
        guard let program = claudeSetup.installer.current() else { throw .claude(.notInstalled) }
        let files = try currentAgentFiles(given, setup: claudeSetup)
        if case .automationSession(let item) = params.profile {
            return try await automationTerminal(
                for: params,
                item: item,
                parts: HostAgentLaunch.Parts(
                    program: program,
                    files: files,
                    pluginFolder: nil,
                    environment: claudeSetup.agentEnvironment(),
                    sessionByWorkspaceID: false
                )
            )
        }
        var pluginFolder: String?
        var bound: ConnectionTarget?
        if case .clean = params.profile {
            guard files.cleanSettings != nil else { throw .internal }
            let scratch = claudeSetup.folders.scratch
            if params.placement.workspace == nil, Self.samePath(params.cwd, scratch.path(percentEncoded: false)) {
                bound = .scratch
                do {
                    try FileManager.default.createDirectory(
                        at: scratch,
                        withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700]
                    )
                } catch {
                    throw .internal
                }
            }
        } else if let project = params.placement.workspace?.project {
            pluginFolder = await flowPluginFolders(of: [project]).first?.folder
            bound = .project(project)
        }
        // The plain secrets bound to its project, every one for Scratch, under everything the launch sets itself.
        var secrets: [String: String] = [:]
        if let bound { secrets = await connectionEnvironment(for: bound) }
        let terminal = HostAgentLaunch.terminal(
            for: params,
            parts: HostAgentLaunch.Parts(
                program: program,
                files: files,
                pluginFolder: pluginFolder,
                environment: secrets.filter { !$0.key.hasPrefix("DRAKKAR_") }
                    .merging(claudeSetup.agentEnvironment()) { _, setup in setup },
                sessionByWorkspaceID: Self.liesByWorkspaceID(params, in: claudeSetup.folders.claudeFolders)
            )
        )
        if bound == .scratch { scratchAgents.insert(params.placement.agentID) }
        return terminal
    }

    private func automationTerminal(
        for params: AgentRunParams,
        item: UUID,
        parts: HostAgentLaunch.Parts
    ) async throws(HostError) -> TerminalOpenParams {
        // Its settings only report its status: without them it would get the regular ones.
        guard parts.files.cleanSettings != nil else { throw .internal }
        var parts = parts
        parts.automationSession = try await automationSession(
            item: item,
            start: params.session,
            agentID: params.placement.agentID
        )
        return HostAgentLaunch.terminal(for: params, parts: parts)
    }

    /// True when `path` and `other` name the same folder, whatever slash ends them.
    private static func samePath(_ path: String, _ other: String) -> Bool {
        func trimmed(_ text: String) -> String {
            text.count > 1 && text.hasSuffix("/") ? String(text.dropLast()) : text
        }
        return trimmed(path) == trimmed(other)
    }

    /// True when the session `params` resumes or forks is only in the folder named after its workspace's id.
    private static func liesByWorkspaceID(_ params: AgentRunParams, in claude: ClaudeFolders) -> Bool {
        let session: String
        switch params.session {
        case .resume(let id), .fork(let id, _): session = id
        case .new, .request: return false
        }
        guard let id = params.placement.workspace?.id.flatMap(UUID.init(uuidString:)) else { return false }
        let byID = claude.projects.appending(path: ProjectFolderName.workspace(id), directoryHint: .isDirectory)
        return FileManager.default.fileExists(
            atPath: byID.appending(path: session + ".jsonl").path(percentEncoded: false)
        )
    }
}
