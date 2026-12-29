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
    private let askModels: @Sendable () async throws -> ToldAgentModels?
    private let log: DrakkarLog?
    private let asks = ClaudePendingAsks()

    /// Claude Code as the user runs it, from `folders`, as on a Mac.
    package init(
        folders: ClaudeFolders,
        models: @escaping @Sendable () async throws -> ToldAgentModels? = { nil },
        log: DrakkarLog? = nil
    ) {
        self.folders = folders
        claudeSetup = nil
        askModels = models
        self.log = log
    }

    /// Claude Code as a server's host installs and signs it in for its agents with `setup`, whose config folder holds
    /// their sessions.
    package init(setup: ClaudeSetup, log: DrakkarLog? = nil) {
        folders = setup.claude.claudeFolders
        claudeSetup = setup
        askModels = {
            try await setup.claudeRunner(processes: setup.processes)
                .models(configuredProgram: nil, environment: setup.agentEnvironment())
        }
        self.log = log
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
        let folders = ClaudeSetupFolders(AgentSetupFolders(AgentKind.claude.hostFolder, in: host))
        let setup = ClaudeSetup(folders: folders, platform: platform, hostEnvironment: hostEnvironment)
        return ServerAgent(adapter: ClaudeHostAdapter(setup: setup, log: platform.log), setup: setup)
    }

    package var hookReader: any AgentHookReader.Type { ClaudeHookReader.self }
    package func newHookReader() -> any AgentHookReader { ClaudeHookReader(asks: asks) }
    package func pendingAskHookReader() -> (any PendingAskHookReader)? { asks }
    package var alwaysWritable: [URL] { EditGuard.writable(in: folders) }
    package var setup: (any HostAgentSetup)? { claudeSetup }

    /// The `asyncRewake` hook of its `Stop` wakes it with the answer; with none waiting the text is typed.
    package func courier(to recipient: AgentRecipient) -> AgentCourier? {
        recipient.endOfTurn ?? recipient.type.map(Self.prompting)
    }

    private static func prompting(by type: @escaping AgentTyping) -> AgentCourier {
        { text in
            // Claude Code's own ⌃S sets a text left at its prompt aside, and brings it back once this one is sent.
            guard await type([0x13]) else { return false }
            try? await Task.sleep(for: .milliseconds(100))
            guard await type(BracketedPaste.bytes(of: text)) else { return false }
            try? await Task.sleep(for: .milliseconds(100))
            let isTypedUnlessItAsksMeanwhile = await type([0x0D])
            return isTypedUnlessItAsksMeanwhile
        }
    }

    package func copyProbe(on platform: any HostPlatform) -> (any AgentCopyProbe)? {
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
            folders: { await projects.folders() },
            mover: ClaudeSessionMoving(home: folders, byWorkspaceID: machine.byWorkspaceID) {
                await store.liveSessions()
            },
            transcript: { await store.transcript(ofSession: $0) }
        )
    }

    package nonisolated(nonsending) func modelsToldByProgram() async -> ToldAgentModels? {
        do {
            return try await askModels()
        } catch {
            log?.notice("Claude Code did not tell its models", detail: ErrorText.of(error))
            return nil
        }
    }

    package func liveSource(over sessions: AgentSessions) -> AsyncStream<AgentLiveNews>? {
        AgentLiveNews.running(sessions.store.liveSessionUpdates()) { asks.note(running: $0) }
    }

    package nonisolated(nonsending) func writeAutomationSessionFiles(_ session: AgentSessionRequest)
        async throws(AgentHeadlessRefusal) -> AgentOwnValue
    {
        let written = try ClaudeSessionFiles(
            servers: session.mcpServers,
            automation: session.folder,
            model: session.model,
            into: session.filesFolder
        )
        return AgentOwnValue(written.files)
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
