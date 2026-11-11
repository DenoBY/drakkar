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

    package init(hookURL: String, token: String, settings: URL, mcpConfig: URL?) {
        self.hookURL = hookURL
        self.token = token
        self.settings = settings
        self.mcpConfig = mcpConfig
    }
}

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
        /// The environment of the host's Claude Code: its config folder, sign-in and proxy (`ClaudeSetup`).
        var environment: [String: String]
        /// True when the session to resume lies in the folder named after the workspace's id, where a move put it.
        var sessionByWorkspaceID: Bool
    }

    /// The terminal that runs the agent of `params`.
    static func terminal(for params: AgentRunParams, parts: Parts) -> TerminalOpenParams {
        let added = params.placement.workspace?.addedFolders ?? []
        // `--add-dir` takes several values, and so does `--mcp-config`: an option after each ends its list.
        var arguments = ClaudeCommandLine.sessionArguments(for: params.session)
        arguments += added.flatMap { [ClaudeCommandLine.addDirOption, $0] }
        if let plugins = parts.pluginFolder { arguments += [ClaudeCommandLine.pluginDirOption, plugins] }
        if let mcp = parts.files.mcpConfig {
            arguments += [ClaudeCommandLine.mcpConfigOption, mcp.path(percentEncoded: false)]
        }
        arguments += ["--settings", parts.files.settings.path(percentEncoded: false)]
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

    /// Names the folder of the agent's sessions in its config folder, instead of its working folder's path.
    static let projectFolderVariable = "CLAUDE_CODE_PROJECT_DIR_NAME"
}

extension HostEngine {
    /// Gives the engine the files its agents start with, written for the hook port its daemon listens on now.
    package func useAgentFiles(_ files: AgentLaunchFiles) {
        agentFiles = files
    }

    /// The terminal of the agent `params` asks the host to launch.
    ///
    /// - Throws: `refused(.notOnThisMachine)` on a host that launches no agents of its own, such as this Mac's, or
    ///   before its hooks listen; `claude(.notInstalled)` before its Claude Code is installed.
    func agentTerminal(for params: AgentRunParams) async throws(HostError) -> TerminalOpenParams {
        guard let claudeSetup, let files = agentFiles, params.agent == .claude else {
            throw .refused(.notOnThisMachine)
        }
        guard let program = claudeSetup.installer.current() else { throw .claude(.notInstalled) }
        var pluginFolder: String?
        if let project = params.placement.workspace?.project {
            pluginFolder = await flowPluginFolders(of: [project]).first?.folder
        }
        return HostAgentLaunch.terminal(
            for: params,
            parts: HostAgentLaunch.Parts(
                program: program,
                files: files,
                pluginFolder: pluginFolder,
                environment: claudeSetup.agentEnvironment(),
                sessionByWorkspaceID: Self.liesByWorkspaceID(params, in: claudeSetup.folders.claudeFolders)
            )
        )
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
