import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarTestSupport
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
    ///   - turnTimings: How long the host waits, and how often it checks, for the turns of its agents.
    ///   - serverProbe: Tells which background shells of an agent serve in place of this Mac's check.
    ///   - liveSessions: The agents' session registry in place of the one of a Claude Code folder with no sessions.
    ///   - listInventory: Reads the projects' lists of workspaces in place of the disk, such as a fake repository's.
    ///   - watchesFolders: Whether the engine watches folders, the projects' lists of workspaces among them, with
    ///     FSEvents; without, it reads a list again on each look, and tells the app of no change it did not look for.
    ///   - deleteParts: What the engine's own Deletes remove with and check processes with, such as the app's spies.
    ///   - flowCommands: Runs the commands of the flows' checks in place of `processes`.
    ///   - flowPlugins: The flow plugins the engine builds, as the app's does; `nil` builds them in a folder of its own.
    ///   - automations: The automations whose files the engine serves, as the app's does; by default none yet.
    ///   - ask: What answers questions about the code of the copies; by default no agent.
    ///   - connections: The copy of the Mac's connections the engine keeps, which makes it a server's; `nil` for none.
    ///   - connectionBook: The Mac's own connections, as the app's engine has them; `nil` for an empty book.
    ///   - claudeSetup: Makes the Claude Code the engine sets up on the machine, as a server's `claude.*` does; `nil`
    ///     for none.
    ///   - sleepHold: Keeps the Mac awake while the engine's agents work; by default one that never touches the
    ///     Mac's power state.
    /// - Returns: The host, for an ``AppStore`` or a ``MachineStore``.
    static func inProcess(
        processes: any ProcessRunner = SystemProcessRunner(),
        trash: @escaping DarwinPlatform.Trash = { _ in throw CocoaError(.featureUnsupported) },
        storage: HostStorage = .inMemory,
        hooks: EngineHookRelay? = nil,
        terminals: (any HostTerminals)? = nil,
        turnTimings: AgentTurnTimings = AgentTurnTimings(),
        serverProbe: (any ServerProbe)? = nil,
        liveSessions: (@Sendable () -> AsyncStream<[AgentPresence]>)? = nil,
        listInventory: (any WorktreeInventory)? = nil,
        watchesFolders: Bool = true,
        deleteParts: DeleteParts = DeleteParts(),
        flowCommands: (any ProcessRunner)? = nil,
        flowPlugins: TestFlowPlugins? = nil,
        automations: AutomationRunnerParts = .idle(),
        ask: AskParts = .unanswered,
        connections: ConnectionStore? = nil,
        connectionBook: (any ConnectionsBook & ConnectionsBookEdits)? = nil,
        claudeSetup: ((any HostPlatform) -> ClaudeSetup)? = nil,
        sleepHold: any SleepHold = FakeSleepHold()
    ) -> LocalHost {
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test")
        let darwin = DarwinPlatform(
            processes: processes,
            trash: trash,
            watcher: FSEventsWatcher.counted,
            sleepHold: sleepHold
        )
        let platform: any HostPlatform =
            if terminals == nil, serverProbe == nil, watchesFolders {
                darwin
            } else {
                PartsInPlace(
                    base: darwin,
                    terminals: terminals ?? darwin.terminals,
                    serverProbe: serverProbe ?? darwin.serverProbe,
                    watcher: watchesFolders ? darwin.watcher : nil
                )
            }
        let setup = claudeSetup?(platform)
        let agent =
            setup.map(ClaudeHostAdapter.init(setup:))
            ?? ClaudeHostAdapter(
                folders: ClaudeFolders(
                    root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)")
                )
            )
        let seams = HostEngine.TestSeams(
            flowCommands: flowCommands,
            turnTimings: turnTimings,
            liveSessions: liveSessions,
            listInventory: listInventory,
            deleteParts: deleteParts,
            connectionsCopy: connectionBook
        )
        let engine =
            if setup == nil, connections == nil {
                HostEngine.userMacForTests(
                    identity: identity,
                    platform: platform,
                    storage: storage,
                    adapters: HostAgentAdapters([agent]),
                    connections: connectionBook ?? MemoryConnectionsBook(),
                    automations: automations,
                    ask: ask,
                    flowPlugins: flowPlugins?.setup ?? .ofItsOwn,
                    flowFold: FlowSlug.folded,
                    seams: seams
                )
            } else {
                HostEngine.serverForTests(
                    identity: identity,
                    platform: platform,
                    storage: storage,
                    adapters: HostAgentAdapters([agent]),
                    connections: connections ?? ConnectionStore(folder: nil, log: DrakkarLog.silent),
                    automations: automations,
                    ask: ask,
                    flowPlugins: flowPlugins?.setup ?? .ofItsOwn,
                    seams: seams
                )
            }
        hooks?.engine.withLock { $0 = engine }
        flowPlugins?.engine.withLock { $0 = engine }
        return LocalHost(
            hostId: identity.hostId,
            build: identity.build,
            connect: { await engine.connectInMemory() }
        )
    }
}

extension FSEventsWatcher {
    nonisolated static var counted: FSEventsWatcher { FSEventsWatcher { LiveWatches.ofProcess.start() } }
}

final class EngineStopper: Sendable {
    private let hooks: EngineHookRelay

    init(_ hooks: EngineHookRelay) {
        self.hooks = hooks
    }

    deinit {
        hooks.stopEngine()
    }
}

/// Counts the holds of this Mac off sleep instead of touching its power state.
final class FakeSleepHold: SleepHold {
    private let state = Mutex<(reason: String?, holds: Int)>((nil, 0))

    func hold(reason: String) -> Bool {
        state.withLock { state in
            if state.reason == nil { state.holds += 1 }
            state.reason = reason
            return true
        }
    }

    func release() {
        state.withLock { $0.reason = nil }
    }

    /// The reason held for, `nil` while not held.
    var reason: String? { state.withLock { $0.reason } }
    var isHeld: Bool { reason != nil }
    /// How many times the hold was taken from released.
    var holds: Int { state.withLock { $0.holds } }
}

/// The macOS platform with other terminals, another check of shells for servers, or no folder watch, in place of its
/// own.
private struct PartsInPlace: HostPlatform {
    let base: DarwinPlatform
    let terminals: any HostTerminals
    let serverProbe: (any ServerProbe)?
    let watcher: (any FolderWatcher)?

    var system: HostSystem { base.system }
    var log: DrakkarLog { base.log }
    var processes: any ProcessRunner { base.processes }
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
    func exchange(_ first: String, _ second: String) -> Int32? { base.exchange(first, second) }
    func excludeFromBackup(_ folder: URL) throws { try base.excludeFromBackup(folder) }
    func runningPrograms() -> Set<String>? { base.runningPrograms() }
    var removesWhatTrashRefuses: Bool { base.removesWhatTrashRefuses }
    var sleepHold: (any SleepHold)? { base.sleepHold }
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

    var routes: Set<HookRoute> { HookRoute.withShim }

    /// Stops the engine for a fixture that goes: a store that started keeps its host, and so the host's folder watches,
    /// for the life of the process.
    func stopEngine() {
        guard let engine = engine.withLock({ $0 }) else { return }
        Task { await engine.stop() }
    }

    func receiveHook(_ body: Data, of agent: AgentKind, agentID: String?) async -> HookReceipt? {
        guard let engine = engine.withLock({ $0 }) else { return HookReceipt(answer: .empty) }
        let request = HookRequest(route: .hook, agent: agent, agentID: agentID, body: [UInt8](body))
        let receipt = await engine.readHook(request)
        guard receipt.answer != .badRequest else { return nil }
        for event in receipt.events { continuation.yield(event) }
        return receipt
    }

    func receiveStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) async {
        guard let engine = engine.withLock({ $0 }) else { return }
        _ = await engine.readHook(HookRequest(route: .statusLine, agent: agent, agentID: agentID, body: [UInt8](body)))
    }

    func forget(session: String) async {
        await engine.withLock({ $0 })?.forgetAgentSession(session)
    }

    func queueHook(_ request: HookRequest) -> HookOrder.Pending<HookAnswer> {
        guard let engine = engine.withLock({ $0 }) else { return .now { .empty } }
        guard request.route == .hook else { return engine.queueHook(request) }
        let read = engine.queueRead(request)
        let continuation = continuation
        return .now {
            let receipt = await read.value(or: HookReceipt(answer: .empty))
            for event in receipt.events { continuation.yield(event) }
            return receipt.answer
        }
    }

    func provideMCPTools(_ handler: any MCPToolHandler) {
        engine.withLock({ $0 })?.provideMCPTools(handler)
    }

    func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) {
        engine.withLock({ $0 })?.provideAgentEnvironment(provider)
    }

    func queueForget(session: String) {
        engine.withLock({ $0 })?.queueForget(session: session)
    }

    /// Waits for the reports of the workspaces the agent in the pane `agentID` created, as the app's hook server has
    /// the engine do for `/reports`.
    func waitForReports(ofAgent agentID: String) async -> WorkspaceReportsAnswer? {
        await engine.withLock({ $0 })?.waitForReports(ofAgent: agentID)
    }

    /// Runs the check of the flow line a hook posted to `/flow`, as the app's hook server has the engine do.
    func flowCheck(_ request: HookRequest) async -> Data? {
        await engine.withLock({ $0 })?.flowCheckReply(request)
    }

    /// Hands the engine what a test played straight into its store in place of an agent's hooks: its turns follow it
    /// in order with the hooks, and tell what their waits and checks find.
    func play(_ notice: DrakkarProtocol.AgentNotice) {
        engine.withLock({ $0 })?.queuePlayed(notice)
    }
}

extension AutomationRunnerParts {
    /// The automations of the data folder `folder` as this Mac's host serves the app's, with nothing that runs.
    ///
    /// - Parameters:
    ///   - folder: The data folder.
    ///   - trash: Where a deleted folder or Inbox item goes.
    /// - Returns: The parts, for the engine's `automations`.
    static func serving(_ folder: AppSupportFolder, trash: @escaping AutomationTrash) -> AutomationRunnerParts {
        AutomationRunnerParts(
            folder: folder.url,
            agents: [:],
            sessions: AgentDefinitions.known.sessionVariables,
            connections: NoAutomationConnections(),
            processes: SystemProcessRunner(),
            loading: AgentDefinitions.known.flowLoadCommands,
            hashing: DarwinPlatform.sha256,
            watcher: nil,
            trash: trash,
            fold: { FlowSlug.folded($0) },
            banners: { _ in },
            leftBehind: MachineProcesses(table: DarwinProcessTable()),
            allPIDs: { [] },
            resolveEnvironment: { [:] },
            appIsRunning: { true },
            schedulerIsAlive: { AutomationBackgroundLock.isHeld(folder) },
            program: "/usr/bin/false",
            log: DrakkarLog.silent
        )
    }
}
