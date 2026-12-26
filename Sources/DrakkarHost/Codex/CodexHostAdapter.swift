import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a host runs Codex, whose sessions live in `folders`: the user's own program on a Mac, the one the host installs
/// on a server.
package struct CodexHostAdapter: HostAgentAdapter {
    package let agent: any AgentDefinition = CodexAgent()
    private let folders: CodexFolders
    private let sockets: CodexSockets
    private let dialer: any CodexServerDialing
    private let processes: any ProcessRunner
    private let program: @Sendable () async -> CodexProgram?
    private let codexSetup: CodexSetup?
    private let log: DrakkarLog?
    private let told = CodexTold()

    package init(
        folders: CodexFolders,
        sockets: CodexSockets,
        dialer: any CodexServerDialing,
        processes: any ProcessRunner,
        program: @escaping @Sendable () async -> CodexProgram?,
        log: DrakkarLog? = nil
    ) {
        self.folders = folders
        self.sockets = sockets
        self.dialer = dialer
        self.processes = processes
        self.program = program
        codexSetup = nil
        self.log = log
    }

    private init(setup: CodexSetup, sockets: CodexSockets, dialer: any CodexServerDialing, log: DrakkarLog) {
        folders = setup.codexFolders
        self.sockets = sockets
        self.dialer = dialer
        processes = setup.processes
        program = { setup.ownProgram() }
        codexSetup = setup
        self.log = log
    }

    /// Codex as a server's host installs and signs it in for its agents, in `<root>/codex`: their `CODEX_HOME` is its
    /// `config/`, apart from the user's own `~/.codex`.
    ///
    /// - Parameters:
    ///   - host: The host's folders.
    ///   - platform: The machine.
    ///   - hostEnvironment: The host's own environment, for its proxy when the client gave none, and its language.
    ///   - sockets: Where the tabs' servers listen, the same for every daemon: a new one goes on with the tabs there.
    ///   - dialer: Connects to the tabs' servers.
    /// - Returns: The agent, with its setup.
    package static func onServer(
        in host: ServerHostFolders,
        platform: any HostPlatform,
        hostEnvironment: [String: String],
        sockets: CodexSockets,
        dialer: any CodexServerDialing
    ) -> ServerAgent {
        let setup = CodexSetup(
            folders: AgentSetupFolders(AgentKind.codex.hostFolder, in: host),
            platform: platform,
            hostEnvironment: hostEnvironment
        )
        let adapter = CodexHostAdapter(
            setup: setup,
            sockets: sockets,
            dialer: dialer,
            log: platform.log
        )
        return ServerAgent(adapter: adapter, setup: setup)
    }

    package var hookReader: any AgentHookReader.Type { CodexHookReader.self }
    package func newHookReader() -> any AgentHookReader { CodexHookReader(told: told) }
    package var alwaysWritable: [URL] { [] }
    package var setup: (any HostAgentSetup)? { codexSetup }

    package func copyProbe(on platform: any HostPlatform) -> any AgentCopyProbe { NoCodexCopies() }

    package func sessions(on machine: AgentSessionsMachine) -> AgentSessions {
        let store = CodexSessions(
            folders: folders,
            threads: CodexThreads(server: CodexShortServer(program: program, processes: processes), log: log),
            watcher: machine.platform.watcher,
            follower: machine.platform.follower
        )
        return AgentSessions(
            store: store,
            folders: { await store.workedFolders() },
            mover: CodexSessionMoving(folders: folders, program: program, processes: processes, log: log)
        )
    }

    package func liveSource(over sessions: AgentSessions) -> AsyncStream<AgentLiveNews>? { nil }

    package func liveSource(at address: String, ofPane agentID: String) -> AsyncStream<AgentLiveNews>? {
        guard address == sockets.path(forPane: agentID) else { return nil }
        return CodexLiveSource(sockets: sockets, pane: agentID, told: told, dialer: dialer, log: log).news()
    }

    package func liveSourceAddress(ofPane agentID: String) -> String? { sockets.path(forPane: agentID) }

    package func liveSourceLeft(ofPane agentID: String) -> String? {
        let socket = sockets.path(forPane: agentID)
        return FileManager.default.fileExists(atPath: socket) ? socket : nil
    }

    package func courier(to recipient: AgentRecipient) -> AgentCourier? {
        guard let session = recipient.seat.session else { return nil }
        let courier = CodexCourier(
            processes: processes,
            sockets: sockets,
            pane: recipient.seat.pane,
            session: session,
            log: log
        )
        guard !recipient.isFromUser else { return { await courier.hand($0) } }
        return { [told] text in
            told.handing(text, toSession: session)
            if await courier.hand(text) { return true }
            _ = told.takesHanded(text, ofSession: session)
            return false
        }
    }

    package func writeAutomationSessionFiles(
        servers: [AgentMCPServer],
        automation: URL,
        model: String?,
        into folder: URL
    ) throws(AgentHeadlessRefusal) -> (folder: String, files: AgentOwnValue) {
        throw AgentHeadlessRefusal(cause: .filesNotWritten, description: "Codex runs no automations on servers yet")
    }

    package func writeServerFiles(
        hookURL: String,
        token: String,
        in folders: ServerAgentFolders,
        env: [String: String]
    ) throws(AgentFileFailure) -> (files: AgentLaunchFiles, leftOut: [AgentFileFailure]) {
        guard let codexSetup else {
            throw AgentFileFailure(path: folders.support.path(percentEncoded: false), reason: "no Codex of the host's")
        }
        try codexSetup.prepareHome()
        let config = (try? StoredFile.read(codexSetup.codexFolders.config)) ?? nil
        let files = try CodexAgentSupport.write(
            for: HookAddress(hookURL: hookURL, mcpURL: HookRoute.mcp.url(besideHookURL: hookURL), token: token),
            in: folders.support,
            sockets: sockets,
            user: CodexUserConfig(toml: config?.lossyUTF8 ?? ""),
            proxy: env
        )
        return (
            AgentLaunchFiles(hookURL: hookURL, token: token, files: AgentOwnValue(files), allowCleanStart: true), []
        )
    }
}

/// Codex makes no copies of a repository for its subagents.
private struct NoCodexCopies: AgentCopyProbe {
    func isHolderAlive(_ lock: AgentLock) async -> Bool { false }
    func holderFolder(of lock: AgentLock) -> URL? { nil }
    func copyBase(gitdir: URL) -> String? { nil }
}
