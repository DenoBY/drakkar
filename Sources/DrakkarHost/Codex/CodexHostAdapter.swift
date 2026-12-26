import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a host runs Codex: the user's own program, whose sessions live in `folders`.
package struct CodexHostAdapter: HostAgentAdapter {
    package let agent: any AgentDefinition = CodexAgent()
    private let folders: CodexFolders
    private let sockets: CodexSockets
    private let dialer: any CodexServerDialing
    private let processes: any ProcessRunner
    private let program: @Sendable () async -> CodexProgram?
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
        self.log = log
    }

    package var hookReader: any AgentHookReader.Type { CodexHookReader.self }
    package func newHookReader() -> any AgentHookReader { CodexHookReader(told: told) }
    package var alwaysWritable: [URL] { [] }
    package var setup: (any HostAgentSetup)? { nil }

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
            mover: NoCodexSessionsToMove()
        )
    }

    package func liveSource(over sessions: AgentSessions) -> AsyncStream<AgentLiveNews>? { nil }

    package func liveSource(at address: String, ofPane agentID: String) -> AsyncStream<AgentLiveNews>? {
        guard address == sockets.path(forPane: agentID) else { return nil }
        return CodexLiveSource(sockets: sockets, pane: agentID, told: told, dialer: dialer, log: log).news()
    }

    package func liveSourceAddress(ofPane agentID: String) -> String? { sockets.path(forPane: agentID) }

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
        throw AgentHeadlessRefusal(cause: .filesNotWritten, description: "Codex does not run on servers yet")
    }

    package func writeServerFiles(
        hookURL: String,
        token: String,
        in folders: ServerAgentFolders,
        env: [String: String]
    ) throws(AgentFileFailure) -> (files: AgentLaunchFiles, leftOut: [AgentFileFailure]) {
        throw AgentFileFailure(
            path: folders.support.path(percentEncoded: false),
            reason: "Codex does not run on servers yet"
        )
    }
}

/// Codex makes no copies of a repository for its subagents.
private struct NoCodexCopies: AgentCopyProbe {
    func isHolderAlive(_ lock: AgentLock) async -> Bool { false }
    func holderFolder(of lock: AgentLock) -> URL? { nil }
    func copyBase(gitdir: URL) -> String? { nil }
}
