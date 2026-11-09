import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarState
import Foundation
import Synchronization

extension LocalHost {
    /// This Mac's host as the app builds it: the engine in this process on the macOS platform.
    ///
    /// - Parameters:
    ///   - processes: What the engine starts its programs with, git among them.
    ///   - trash: Where its git moves what a conflict's choice removes; by default nothing goes.
    ///   - storage: Where it keeps the projects' data; by default only while the test runs.
    ///   - hooks: Hands a hook server's hooks to the engine, as the app's composition root does; `nil` leaves the
    ///     engine without hooks.
    ///   - terminals: The terminals in place of this Mac's, such as a server's sessions; `nil` keeps this Mac's.
    /// - Returns: The host, for an ``AppStore`` or a ``MachineStore``.
    static func inProcess(
        processes: any ProcessRunner = SystemProcessRunner(),
        trash: @escaping DarwinPlatform.Trash = { _ in throw CocoaError(.featureUnsupported) },
        storage: HostStorage = .inMemory,
        hooks: EngineHookRelay? = nil,
        terminals: (any HostTerminals)? = nil
    ) -> LocalHost {
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test")
        let darwin = DarwinPlatform(processes: processes, trash: trash)
        let engine = HostEngine(
            identity: identity,
            platform: terminals.map { TerminalsInPlace(base: darwin, terminals: $0) as any HostPlatform } ?? darwin,
            storage: storage,
            claude: ClaudeFolders(
                root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)")
            ),
            agents: AgentAdapters.registry
        )
        hooks?.engine.withLock { $0 = engine }
        return LocalHost(
            hostId: identity.hostId,
            build: identity.build,
            connect: { await engine.connectInMemory() }
        )
    }
}

/// The macOS platform with other terminals in place of its own.
private struct TerminalsInPlace: HostPlatform {
    let base: DarwinPlatform
    let terminals: any HostTerminals

    var system: HostSystem { base.system }
    var log: any HostLog { base.log }
    var processes: any ProcessRunner { base.processes }
    var watcher: (any FolderWatcher)? { base.watcher }
    var shell: String { base.shell }
    var follower: any FileFollower { base.follower }
    var sha256: SHA256Source { base.sha256 }
    var processTable: any ProcessTable { base.processTable }
    func processStart(of pid: Int32) -> ProcessStart { base.processStart(of: pid) }
    func creationDate(ofPath path: String) -> Date? { base.creationDate(ofPath: path) }
    func trash(_ item: URL) throws { try base.trash(item) }
    func folderName(ofRealPath realPath: String) -> String { base.folderName(ofRealPath: realPath) }
    func copy(_ source: String, to destination: String, event: (FileCopyEvent) -> FileCopyStep) -> Int32? {
        base.copy(source, to: destination, event: event)
    }
    func excludeFromBackup(_ folder: URL) throws { try base.excludeFromBackup(folder) }
    func runningPrograms() -> Set<String>? { base.runningPrograms() }
}

/// Hands a hook server's hooks to the engine of an in-process host made after the server, keeping every event the
/// engine told.
final class EngineHookRelay: HookReceiver, Sendable {
    let engine = Mutex<HostEngine?>(nil)
    /// Every event the engine told, in order.
    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation

    init() {
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
    }

    func receiveHook(_ body: Data, of agent: AgentKind, agentID: String?) async -> AgentHookReading? {
        guard let engine = engine.withLock({ $0 }) else { return AgentHookReading(events: []) }
        let request = HookRequest(route: .hook, agent: agent, agentID: agentID, body: [UInt8](body))
        let receipt = await engine.readHook(request)
        guard receipt.answer != .badRequest else { return nil }
        for event in receipt.events { continuation.yield(event) }
        return AgentHookReading(
            events: receipt.events,
            reply: receipt.reply,
            output: receipt.answer.body.isEmpty ? nil : Data(receipt.answer.body)
        )
    }

    func receiveStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) async {
        guard let engine = engine.withLock({ $0 }) else { return }
        _ = await engine.readHook(HookRequest(route: .statusLine, agent: agent, agentID: agentID, body: [UInt8](body)))
    }

    func forget(session: String) async {
        await engine.withLock({ $0 })?.forgetAgentSession(session)
    }

    func queueHook(_ body: Data, of agent: AgentKind, agentID: String?) -> @Sendable () async -> AgentHookReading? {
        guard let engine = engine.withLock({ $0 }) else { return { AgentHookReading(events: []) } }
        let read = engine.queueRead(HookRequest(route: .hook, agent: agent, agentID: agentID, body: [UInt8](body)))
        let continuation = continuation
        return {
            let receipt = await read.value(or: HookReceipt(answer: .empty))
            guard receipt.answer != .badRequest else { return nil }
            for event in receipt.events { continuation.yield(event) }
            return AgentHookReading(
                events: receipt.events,
                reply: receipt.reply,
                output: receipt.answer.body.isEmpty ? nil : Data(receipt.answer.body)
            )
        }
    }

    func queueStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) -> @Sendable () async -> Void {
        guard let engine = engine.withLock({ $0 }) else { return {} }
        let read = engine.queueRead(
            HookRequest(route: .statusLine, agent: agent, agentID: agentID, body: [UInt8](body))
        )
        return { _ = await read.value(or: HookReceipt(answer: .empty)) }
    }

    func queueForget(session: String) {
        engine.withLock({ $0 })?.queueForget(session: session)
    }

    func fillAgentCopy(_ post: AgentCopyPost) async -> Bool {
        await engine.withLock({ $0 })?.fillAgentCopy(post) ?? false
    }
}
