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
    private let asks: CodexPendingAsks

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
        asks = Self.asks(sockets, dialer, processes, log)
    }

    private init(setup: CodexSetup, sockets: CodexSockets, dialer: any CodexServerDialing, log: DrakkarLog) {
        folders = setup.codexFolders
        self.sockets = sockets
        self.dialer = dialer
        processes = setup.processes
        program = { setup.ownProgram() }
        codexSetup = setup
        self.log = log
        asks = Self.asks(sockets, dialer, setup.processes, log)
    }

    private static func asks(
        _ sockets: CodexSockets,
        _ dialer: any CodexServerDialing,
        _ processes: any ProcessRunner,
        _ log: DrakkarLog?
    ) -> CodexPendingAsks {
        CodexPendingAsks(CodexTabReach(sockets: sockets, dialer: dialer, processes: processes, log: log))
    }

    /// Codex as a server's host installs and signs it in for its agents, in `<root>/codex`: their `CODEX_HOME` is its
    /// `config/`, apart from the user's own `~/.codex`.
    ///
    /// - Parameters:
    ///   - host: The host's folders.
    ///   - platform: The machine.
    ///   - hostEnvironment: The host's own environment, for its proxy when the client gave none, and its language.
    ///   - parts: What only the host's program knows.
    /// - Returns: The agent, with its setup.
    package static func onServer(
        in host: ServerHostFolders,
        platform: any HostPlatform,
        hostEnvironment: [String: String],
        parts: CodexServerParts
    ) -> ServerAgent {
        let setup = CodexSetup(
            folders: AgentSetupFolders(AgentKind.codex.hostFolder, in: host),
            platform: platform,
            hostEnvironment: hostEnvironment,
            commandCheck: parts.commandCheck
        )
        let adapter = CodexHostAdapter(
            setup: setup,
            sockets: parts.sockets,
            dialer: parts.dialer,
            log: platform.log
        )
        return ServerAgent(adapter: adapter, setup: setup)
    }

    package var hookReader: any AgentHookReader.Type { CodexHookReader.self }
    package func newHookReader() -> any AgentHookReader { CodexHookReader(told: told, asks: asks) }
    package var alwaysWritable: [URL] { [] }
    package var setup: (any HostAgentSetup)? { codexSetup }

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
            mover: CodexSessionMoving(folders: folders, program: program, processes: processes, log: log),
            transcript: { [folders] in folders.rollout(ofSession: $0) }
        )
    }

    package nonisolated(nonsending) func modelsToldByProgram() async -> ToldAgentModels? {
        let server = CodexShortServer(program: program, processes: processes, limits: .init(answer: .seconds(10)))
        let told = await modelsTold(by: server)
        await server.close()
        return told
    }

    private nonisolated(nonsending) func modelsTold(by server: CodexShortServer) async -> ToldAgentModels? {
        do throws(CodexQuestionError) {
            let listed = try await server.rows(ofAllPages: CodexQuestion.models(after:))
            let models = listed.compactMap { $0["hidden"]?.boolValue == true ? nil : Self.model($0) }
            guard !models.isEmpty else { return nil }
            return ToldAgentModels(models: models, defaultModel: await defaultModel(told: listed, by: server))
        } catch {
            log?.notice("Codex did not tell its models", detail: ErrorText.of(error))
            return nil
        }
    }

    private nonisolated(nonsending) func defaultModel(told listed: [JSONValue], by server: CodexShortServer) async
        -> AgentModel?
    {
        do throws(CodexQuestionError) {
            let settings = try await server.ask(.config(in: "/"))
            guard let id = CodexDefaultModel.id(in: settings, listed: listed) else { return nil }
            return listed.lazy.compactMap(Self.model).first { $0.id == id } ?? AgentModel(id: id, label: id)
        } catch {
            log?.notice("Codex did not tell its default model", detail: ErrorText.of(error))
            return nil
        }
    }

    private static func model(_ row: JSONValue) -> AgentModel? {
        guard let id = row["model"]?.stringValue else { return nil }
        return AgentModel(id: id, label: row["displayName"]?.stringValue ?? id)
    }

    package func liveSource(over sessions: AgentSessions) -> AsyncStream<AgentLiveNews>? { nil }

    package func liveSource(at address: String, ofPane agentID: String) -> AsyncStream<AgentLiveNews>? {
        guard address == sockets.path(forPane: agentID) else { return nil }
        let source = CodexLiveSource(sockets: sockets, pane: agentID, told: told, dialer: dialer, log: log)
        return asks.following(source.news(), ofPane: agentID)
    }

    package func pendingAskSource() -> (any PendingAskSource)? { asks }

    package func liveSourceAddress(ofPane agentID: String) -> String? { sockets.path(forPane: agentID) }

    package func liveSourceLeft(ofPane agentID: String) -> String? {
        let socket = sockets.path(forPane: agentID)
        return FileManager.default.fileExists(atPath: socket) ? socket : nil
    }

    package func courier(to recipient: AgentRecipient) -> AgentCourier? {
        guard let session = recipient.seat.session, let courier = asks.courier(to: recipient.seat) else { return nil }
        let window = asks.window(ofPane: recipient.seat.pane)
        let (told, isFromUser) = (told, recipient.isFromUser)
        return { text in
            window?.hands(text)
            if !isFromUser { told.handing(text, toSession: session) }
            if await courier.hand(text) { return true }
            window?.handedNothing(text)
            if !isFromUser { _ = told.takesHanded(text, ofSession: session) }
            return false
        }
    }

    package func modelSetter(for seat: AgentSeat) -> AgentModelSetter? {
        guard let chat = asks.modelOfChat(at: seat) else { return nil }
        return { [told] model async throws(HostError) in
            try await chat.set(model)
            told.tell(.settings, ofPane: seat.pane)
        }
    }

    package func queueSender(for seat: AgentSeat) -> AgentQueueSender? {
        guard let queue = asks.queue(at: seat) else { return nil }
        return { () async throws(HostError) in try await queue.sendNow() }
    }

    private var sessionFiles: CodexSessionFiles {
        CodexSessionFiles(codex: { [program] _ in await program() }, processes: processes)
    }

    package nonisolated(nonsending) func writeAutomationSessionFiles(_ session: AgentSessionRequest)
        async throws(AgentHeadlessRefusal) -> AgentOwnValue
    {
        AgentOwnValue(try await sessionFiles.write(session))
    }

    package nonisolated(nonsending) func files(
        _ files: AgentOwnValue,
        goingOnWith session: String,
        in folder: String,
        besides folders: [String]
    ) async -> AgentOwnValue {
        guard var own = files.read(as: CodexLaunchFiles.self), let program = await program() else { return files }
        own.question = await sessionFiles.question(
            session,
            about: URL(filePath: folder, directoryHint: .isDirectory),
            besides: folders.map { URL(filePath: $0, directoryHint: .isDirectory) },
            program: program.executable
        )
        return AgentOwnValue(own)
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

package struct CodexServerParts: Sendable {
    /// Where the tabs' servers listen, the same for every daemon: a new one goes on with the tabs there.
    let sockets: CodexSockets
    let dialer: any CodexServerDialing
    let commandCheck: AgentCommandChecking

    package init(
        sockets: CodexSockets,
        dialer: any CodexServerDialing,
        commandCheck: @escaping AgentCommandChecking
    ) {
        self.sockets = sockets
        self.dialer = dialer
        self.commandCheck = commandCheck
    }
}
