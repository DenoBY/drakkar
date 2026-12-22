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
/// port, the project's flow plugins and an environment built from nothing; the command is the agent's own
/// (``AgentDefinition/command(for:)``), as the Mac's launcher starts its agents.
enum HostAgentLaunch {
    /// What one start needs beside the client's params.
    struct Parts {
        /// The agent it starts.
        var agent: any AgentDefinition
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
    /// A clean start (``AgentRunProfile/clean(permissionMode:)``) and a session of an automation get the settings
    /// that only report their status. A session of an automation starts in the automation's folder with its run's
    /// tools, servers, skills and model, the project to read, and no sandbox: the user approves its commands.
    ///
    /// - Parameters:
    ///   - params: What the client asked.
    ///   - parts: What the host adds: for a clean start, its settings among the files.
    /// - Returns: The terminal.
    /// - Throws: `internal` for a clean start or a session of an automation without the settings that only report
    ///   status: the regular ones would bring the agent Drakkar's flows and tools.
    static func terminal(for params: AgentRunParams, parts: Parts) throws(HostError) -> TerminalOpenParams {
        var cwd = params.cwd
        var added = params.placement.workspace?.addedFolders ?? []
        var environment = parts.environment.merging(params.environment) { _, workspace in workspace }
        let profile: AgentLaunchProfile
        if let session = parts.automationSession {
            profile = .automationSession(tools: session.tools, files: session.files, model: session.model)
            cwd = session.folder
            added = session.project.map { [$0] } ?? []
            // The secrets turned on for the automation, under everything the launch sets itself.
            environment = session.secrets.filter { !$0.key.hasPrefix("DRAKKAR_") }
                .merging(parts.environment) { _, setup in setup }
        } else if case .clean(let mode) = params.profile {
            profile = .clean(permissionMode: mode)
        } else {
            profile = .regular
        }
        var settings = parts.files.settings
        if profile != .regular {
            guard let statusOnly = parts.files.cleanSettings else { throw .internal }
            settings = statusOnly
        }
        let command = parts.agent.command(
            for: AgentCommandRequest(
                session: params.session,
                addedFolders: added,
                profile: profile,
                pluginFolder: parts.pluginFolder,
                settings: settings.path(percentEncoded: false),
                mcpConfig: parts.files.mcpConfig?.path(percentEncoded: false),
                agentID: params.placement.agentID,
                hookURL: parts.files.hookURL,
                token: parts.files.token
            )
        )
        environment.merge(command.environment) { _, own in own }
        if parts.sessionByWorkspaceID, let id = params.placement.workspace?.id.flatMap(UUID.init(uuidString:)) {
            environment[projectFolderVariable] = ProjectFolderName.workspace(id)
        }
        let line = [parts.program.path(percentEncoded: false)] + command.arguments
        return TerminalOpenParams(
            cwd: cwd,
            command: line,
            commandLine: line.map(ShellQuote.word).joined(separator: " "),
            environment: environment,
            size: params.size,
            placement: params.placement
        )
    }

    /// Names the folder of the agent's sessions in its config folder, instead of its working folder's path.
    static let projectFolderVariable = "CLAUDE_CODE_PROJECT_DIR_NAME"
}
