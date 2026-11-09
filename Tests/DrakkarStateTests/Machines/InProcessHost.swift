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
    /// - Returns: The host, for an ``AppStore`` or a ``MachineStore``.
    static func inProcess(
        processes: any ProcessRunner = SystemProcessRunner(),
        trash: @escaping DarwinPlatform.Trash = { _ in throw CocoaError(.featureUnsupported) },
        storage: HostStorage = .inMemory,
        hooks: EngineHookRelay? = nil
    ) -> LocalHost {
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test")
        let engine = HostEngine(
            identity: identity,
            platform: DarwinPlatform(processes: processes, trash: trash),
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
        return AgentHookReading(events: receipt.events, reply: receipt.reply)
    }

    func receiveStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) async {
        guard let engine = engine.withLock({ $0 }) else { return }
        _ = await engine.readHook(HookRequest(route: .statusLine, agent: agent, agentID: agentID, body: [UInt8](body)))
    }

    func forget(session: String) async {
        await engine.withLock({ $0 })?.forgetAgentSession(session)
    }

    func fillAgentCopy(_ post: AgentCopyPost) async -> Bool {
        await engine.withLock({ $0 })?.fillAgentCopy(post) ?? false
    }
}
