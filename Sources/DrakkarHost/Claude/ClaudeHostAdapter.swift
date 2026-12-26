import DrakkarLocalFiles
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
    package let agent: any AgentDefinition = ClaudeAgent()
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
    ///   - host: The host's folders; the sign-in and the proxy are kept in its secrets.
    ///   - platform: The machine.
    ///   - hostEnvironment: The host's own environment, for its proxy when the client gave none, and its language.
    /// - Returns: The agent, with its setup.
    package static func onServer(
        in host: ServerHostFolders,
        platform: any HostPlatform,
        hostEnvironment: [String: String]
    ) -> ServerAgent {
        let folders = ClaudeSetupFolders(
            root: host.root.appending(path: ClaudeHostFolder.name, directoryHint: .isDirectory),
            secrets: host.secrets,
            home: host.home,
            machine: host.machine
        )
        let setup = ClaudeSetup(folders: folders, platform: platform, hostEnvironment: hostEnvironment)
        return ServerAgent(adapter: ClaudeHostAdapter(setup: setup), setup: setup)
    }

    package var hookReader: any AgentHookReader.Type { ClaudeHookReader.self }
    package var alwaysWritable: [URL] { EditGuard.writable(in: folders) }
    package var setup: (any HostAgentSetup)? { claudeSetup }

    /// The `asyncRewake` hook of its `Stop` wakes it with the answer.
    package func courier(to recipient: AgentRecipient) -> AgentCourier? { recipient.endOfTurn }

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
            index: machine.cache.map { SessionIndexFile.inside($0.folder, build: $0.build) },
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

    package func liveSource(over sessions: AgentSessions) -> AsyncStream<AgentLiveNews>? {
        AgentLiveNews.running(sessions.store.liveSessionUpdates())
    }

    package func writeAutomationSessionFiles(
        servers: [AgentMCPServer],
        automation: URL,
        model: String?,
        into folder: URL
    ) throws(AgentHeadlessRefusal) -> (folder: String, files: AgentOwnValue) {
        let written = try ClaudeSessionFiles(servers: servers, automation: automation, model: model, into: folder)
        return (written.folder, AgentOwnValue(written.files))
    }

    package func writeServerFiles(
        hookURL: String,
        token: String,
        in folders: ServerAgentFolders,
        env: [String: String]
    ) throws(AgentFileFailure) -> (files: AgentLaunchFiles, leftOut: [AgentFileFailure]) {
        let user = ClaudeFolders(environment: folders.environment, home: folders.home)
        let written = try ClaudeAgentSupport.write(hookURL: hookURL, in: folders.support, user: user, env: env)
        let files = AgentLaunchFiles(
            hookURL: hookURL,
            token: token,
            files: AgentOwnValue(
                ClaudeLaunchFiles(
                    settings: written.settings,
                    mcpConfig: written.mcpConfig,
                    cleanSettings: written.cleanSettings
                )
            ),
            allowCleanStart: written.cleanSettings != nil
        )
        return (files, written.leftOut)
    }
}
