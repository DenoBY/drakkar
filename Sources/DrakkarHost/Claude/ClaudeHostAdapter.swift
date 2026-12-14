import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a host runs Claude Code, whose sessions live in `folders`.
package struct ClaudeHostAdapter: HostAgentAdapter {
    /// Claude Code's folder on the machine: its session registry, transcripts and the folders it writes in.
    package let folders: ClaudeFolders
    private let claudeSetup: ClaudeSetup?

    /// Claude Code as the user runs it, from `folders`, as on a Mac.
    package init(folders: ClaudeFolders) {
        self.folders = folders
        claudeSetup = nil
    }

    /// Claude Code as a server's host installs and signs it in for its agents with `setup`, whose config folder holds
    /// their sessions.
    package init(setup: ClaudeSetup) {
        folders = setup.folders.claudeFolders
        claudeSetup = setup
    }

    /// Claude Code as a server's host installs and signs it in for its agents, in `<root>/claude`: the agents'
    /// `CLAUDE_CONFIG_DIR` is its `config/`, apart from the user's own `~/.claude`.
    ///
    /// - Parameters:
    ///   - root: The host's folder, `~/.drakkar-host`.
    ///   - secrets: The host's folder of secrets, where the sign-in and the proxy are kept.
    ///   - home: The user's home on the server, the agents' `HOME`.
    ///   - machine: The key of this machine among those sharing the home.
    ///   - platform: The machine.
    ///   - hostEnvironment: The host's own environment, for its proxy when the client gave none, and its language.
    /// - Returns: The agent, with its setup.
    package static func onServer(
        root: URL,
        secrets: URL,
        home: String,
        machine: String,
        platform: any HostPlatform,
        hostEnvironment: [String: String]
    ) -> ServerAgent {
        let folders = ClaudeSetupFolders(
            root: root.appending(path: "claude", directoryHint: .isDirectory),
            secrets: secrets,
            home: home,
            machine: machine
        )
        let setup = ClaudeSetup(folders: folders, platform: platform, hostEnvironment: hostEnvironment)
        return ServerAgent(adapter: ClaudeHostAdapter(setup: setup), setup: setup)
    }

    package var kind: AgentKind { .claude }
    package var profile: AgentProfile { ClaudeAgent.profile }
    package var capabilities: AgentCapabilities { ClaudeAgent.capabilities }
    package var hookReader: any AgentHookReader.Type { ClaudeHookReader.self }
    package var flowDialect: (any FlowDialect)? { ClaudeFlowDialect() }
    package var timings: AgentTimings { .claude }
    package var alwaysWritable: [URL] { EditGuard.writable(in: folders) }
    package var setup: (any HostAgentSetup)? { claudeSetup }
    package var sessionVariables: SessionVariables { ClaudeAgent.sessionVariables }
    package var flowLoadCommands: any FlowLoadCommands { ClaudeLoadCommands() }

    package func copyProbe(on platform: any HostPlatform) -> any AgentCopyProbe {
        ClaudeCopyProbe(home: folders, processStart: { platform.processStart(of: $0) })
    }

    package func sessions(on machine: AgentSessionsMachine) -> AgentSessions {
        let platform = machine.platform
        let store = ClaudeSessions(
            home: folders,
            watcher: platform.watcher ?? NoFolderWatcher(),
            follower: platform.follower,
            log: platform.log,
            index: machine.index,
            byWorkspaceID: machine.byWorkspaceID,
            isRunning: { ClaudeSessions.isRunning($0, processStart: platform.processStart(of:)) }
        )
        let projects = ClaudeProjects(home: folders)
        return AgentSessions(
            store: store,
            projects: { await projects.projects(worktreesRoot: $0) },
            mover: SessionMover(
                home: folders,
                folders: machine.moves,
                gates: machine.gates,
                platform: platform,
                byWorkspaceID: machine.byWorkspaceID,
                running: { await store.liveSessions() }
            )
        )
    }

    package func flowPluginRoot(in folder: URL) -> URL {
        ClaudeFlowPlugin.root(in: folder)
    }

    package func writeAutomationSessionFiles(
        servers: [AgentMCPServer],
        automation: URL,
        model: String?,
        into folder: URL
    ) throws(AgentHeadlessRefusal) -> (folder: String, files: AgentSessionFiles) {
        let written = try ClaudeSessionFiles(servers: servers, automation: automation, model: model, into: folder)
        return (written.folder, written.files)
    }

    package func writeServerFiles(
        hookURL: String,
        token: String,
        in support: URL,
        home: String,
        environment: [String: String],
        env: [String: String]
    ) throws(AgentFileFailure) -> (files: AgentLaunchFiles, leftOut: [AgentFileFailure]) {
        let user = ClaudeFolders(environment: environment, home: home)
        let written = try ClaudeAgentSupport.write(hookURL: hookURL, in: support, user: user, env: env)
        let files = AgentLaunchFiles(
            hookURL: hookURL,
            token: token,
            settings: written.settings,
            mcpConfig: written.mcpConfig,
            cleanSettings: written.cleanSettings
        )
        return (files, written.leftOut)
    }
}
