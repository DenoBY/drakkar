import DrakkarLocalFiles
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
    package var files: AgentOwnValue
    package var allowCleanStart: Bool

    package init(hookURL: String, token: String, files: AgentOwnValue, allowCleanStart: Bool) {
        self.hookURL = hookURL
        self.token = token
        self.files = files
        self.allowCleanStart = allowCleanStart
    }
}

struct AgentTerminal {
    var terminal: TerminalOpenParams
    var liveSourceAddress: String?
    var endsWhenIdle = false
}

/// Writes a server's agent files for its hook port, `env` in their settings over the project's and the user's: the
/// proxy the client gave, else the exceptions that keep the hooks out of any other.
package typealias AgentFilesWriter = @Sendable (_ env: [String: String]) throws(AgentFileFailure) -> AgentLaunchFiles

/// The terminal of an agent a server's host launches itself (`agent.run`): the host's own program, the files of its hook
/// port, the project's built flow and an environment built from nothing; the command is the agent's own
/// (``AgentDefinition/command(for:)``), as the Mac's launcher starts its agents.
enum HostAgentLaunch {
    /// What one start needs beside the client's params.
    struct Parts {
        /// The agent it starts.
        var agent: any AgentDefinition
        var program: URL
        var files: AgentLaunchFiles
        var flowFolders: [String]
        /// The environment of the host's agent: its config folder, sign-in, and the host's own proxy when the
        /// client gave none (``HostAgentSetup``).
        var environment: [String: String]
        /// True when the session to resume lies in the folder named after the workspace's id, where a move put it.
        var sessionByWorkspaceID: Bool
        var automationSession: AutomationSessionLaunch?
        var firstFiles: FirstFiles?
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
    /// - Throws: `internal` for a start whose files are missing, such as a clean one's: the regular ones would bring
    ///   the agent Drakkar's flows and tools.
    static func terminal(for params: AgentRunParams, parts: Parts) throws(HostError) -> AgentTerminal {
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
        let request = AgentCommandRequest(
            session: params.session,
            addedFolders: added,
            filesReadWithoutAsking: params.session.prompt.flatMap { parts.firstFiles?.named(in: $0) } ?? [],
            profile: profile,
            folder: cwd,
            flowFolders: parts.flowFolders,
            asksTrust: params.asksTrust ?? false,
            model: params.model,
            files: parts.files.files,
            movedWorkspace: parts.sessionByWorkspaceID
                ? params.placement.workspace?.id.flatMap(UUID.init(uuidString:)) : nil,
            agentID: params.placement.agentID,
            hookURL: parts.files.hookURL,
            token: parts.files.token
        )
        let command: AgentCommand
        do throws(AgentLaunchError) {
            command = try parts.agent.command(for: request)
        } catch {
            throw .internal
        }
        environment.merge(command.environment) { _, own in own }
        let line = command.line(of: parts.program)
        let terminal = TerminalOpenParams(
            cwd: cwd,
            command: line,
            commandLine: line.map(ShellQuote.word).joined(separator: " "),
            environment: environment,
            size: params.size,
            placement: params.placement
        )
        return AgentTerminal(
            terminal: terminal,
            liveSourceAddress: command.liveSourceAddress,
            endsWhenIdle: profile.endsWhenIdle
        )
    }
}
