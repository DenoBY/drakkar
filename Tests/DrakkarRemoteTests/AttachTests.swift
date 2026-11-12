import Darwin
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarRemote

/// `drakkar-remote attach` and the app's broker, over a host in memory whose terminals the test plays: the
/// helper writes what the session sends, sends what is typed, and the broker attaches again after a drop with
/// where the screen is.
@Suite(.hangGuard)
struct AttachTests {
    let folder: ShortDirectory
    let terminals = PlayedTerminals()
    let engine: HostEngine
    let client: HostClient
    let broker: AttachBroker
    let session = TerminalSessionID(rawValue: "played")

    init() throws {
        folder = try ShortDirectory()
        engine = HostEngine(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "attach"), build: "attach"),
            platform: PlayedPlatform(terminals: terminals),
            storage: .inMemory,
            // Not there: the user's own is never read by a test.
            claude: ClaudeFolders(root: URL(filePath: folder.directory.path + "/no-claude")),
            agents: AgentRegistry([])
        )
        client = HostClient(
            identity: HostClient.Identity(
                build: "attach",
                client: ClientInfo(kind: .mac, id: "attach", name: "Attach"),
                requiresExactBuild: true
            )
        )
        broker = AttachBroker(socketPath: folder.directory.file("attach.sock"))
    }

    /// Runs the helper for `pane` on pipes: what the test types and what the helper writes.
    func helper(pane: String, token: String) throws -> RunningHelper {
        try RunningHelper(socket: broker.socketPath, pane: pane, token: token)
    }

    @Test
    func helperWritesTheSessionAndSendsWhatIsTyped() async throws {
        try await client.connect(over: await engine.connectInMemory())
        try await broker.start()
        let token = await broker.register("pane", AttachBroker.Pane(client: client, session: session))
        let helper = try helper(pane: "pane", token: token)
        #expect(await eventually { helper.written.hasPrefix("\u{1B}cscreen") })
        await terminals.send(Array("live".utf8))
        #expect(await eventually { helper.written == "\u{1B}cscreenlive" })
        try helper.type("typed")
        #expect(await eventually { terminals.typed == "typed" })
        await terminals.end()
        #expect(await helper.status() == 0)
        await broker.stop()
    }

    @Test
    func brokerAttachesAgainWithWhereTheScreenIsAfterADrop() async throws {
        try await client.connect(over: await engine.connectInMemory())
        try await broker.start()
        let token = await broker.register("pane", AttachBroker.Pane(client: client, session: session))
        let helper = try helper(pane: "pane", token: token)
        #expect(await eventually { helper.written == "\u{1B}cscreen" })
        await terminals.send(Array("live".utf8))
        #expect(await eventually { helper.written == "\u{1B}cscreenlive" })
        await client.disconnect()
        try await client.connect(over: await engine.connectInMemory())
        #expect(await eventually { terminals.attaches.count == 2 })
        #expect(terminals.attaches.last?.resume == TerminalPosition(epoch: 1, offset: 4))
        await terminals.send(Array(" again".utf8))
        #expect(await eventually { helper.written == "\u{1B}cscreenlive again" })
        try helper.type("x")
        #expect(await eventually { terminals.typed == "x" })
        await terminals.end()
        #expect(await helper.status() == 0)
        // It ended with its agent, after the machine answered again.
        #expect(await broker.endedWithMachine("pane") == nil)
        await broker.stop()
    }

    @Test
    func brokerTellsWhenAPaneIsAttachedAgain() async throws {
        try await client.connect(over: await engine.connectInMemory())
        try await broker.start()
        let token = await broker.register("pane", AttachBroker.Pane(client: client, session: session))
        #expect(await !broker.waitAttached("other", within: .seconds(5)))
        // No helper yet: nothing is attached.
        #expect(await !broker.waitAttached("pane", within: .milliseconds(100)))
        let helper = try helper(pane: "pane", token: token)
        #expect(await broker.waitAttached("pane", within: .seconds(30)))
        await client.disconnect()
        #expect(await eventually { await !broker.waitAttached("pane", within: .milliseconds(10)) })
        // One who waits while the machine is away goes on once the pane attaches again.
        let waiting = Task { await broker.waitAttached("pane", within: .seconds(30)) }
        try await client.connect(over: await engine.connectInMemory())
        #expect(await waiting.value)
        await terminals.end()
        #expect(await helper.status() == 0)
        await broker.stop()
    }

    @Test
    func aSessionGoneWithAHostStartedAnewEndedWithTheMachine() async throws {
        try await client.connect(over: await engine.connectInMemory())
        try await broker.start()
        let token = await broker.register("pane", AttachBroker.Pane(client: client, session: session))
        let helper = try helper(pane: "pane", token: token)
        #expect(await broker.waitAttached("pane", within: .seconds(30)))
        await client.disconnect()
        // The machine restarted: a host of a new run, which knows no session.
        let restarted = HostEngine(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "attach"), build: "attach"),
            platform: PlayedPlatform(terminals: PlayedTerminals(gone: true)),
            storage: .inMemory,
            claude: ClaudeFolders(root: URL(filePath: folder.directory.path + "/no-claude")),
            agents: AgentRegistry([])
        )
        try await client.connect(over: await restarted.connectInMemory())
        #expect(await helper.status() == 0)
        #expect(await broker.endedWithMachine("pane") != nil)
        await broker.remove("pane")
        #expect(await broker.endedWithMachine("pane") == nil)
        await broker.stop()
    }

    @Test
    func aSessionThatEndedWhileTheSameHostWasAwayDidNotEndWithTheMachine() async throws {
        try await client.connect(over: await engine.connectInMemory())
        try await broker.start()
        let token = await broker.register("pane", AttachBroker.Pane(client: client, session: session))
        let helper = try helper(pane: "pane", token: token)
        #expect(await broker.waitAttached("pane", within: .seconds(30)))
        await client.disconnect()
        // Its agent ended meanwhile: the same host knows the session no more.
        terminals.vanish()
        try await client.connect(over: await engine.connectInMemory())
        #expect(await helper.status() == 0)
        #expect(await broker.endedWithMachine("pane") == nil)
        await broker.stop()
    }

    @Test
    func helperThatLeavesDetachesTheSession() async throws {
        try await client.connect(over: await engine.connectInMemory())
        try await broker.start()
        let token = await broker.register("pane", AttachBroker.Pane(client: client, session: session))
        let helper = FrameConnection(transport: try LocalSocket.dial(broker.socketPath), role: .client)
        await helper.start()
        let open = RPCRequest(
            id: RequestID(rawValue: 1),
            method: RPCMethod.attachOpen.name,
            params: AttachOpenParams(pane: "pane", token: token, size: TerminalSize(cols: 80, rows: 24), inputStream: 1)
        )
        try helper.sendRPC(try RPCCoding.encode(open))
        #expect(await eventually { terminals.attaches.count == 1 })
        await helper.close()
        #expect(await eventually { terminals.detaches == 1 })
        await broker.stop()
    }

    @Test
    func connectionThatNamesNoPaneInTimeIsClosed() async throws {
        let broker = AttachBroker(socketPath: folder.directory.file("silent.sock"), openTimeout: .milliseconds(100))
        try await broker.start()
        let silent = FrameConnection(
            transport: try LocalSocket.dial(broker.socketPath),
            role: .client,
            configuration: .inMemory
        )
        await silent.start()
        #expect(await eventually { await silent.end != nil })
        await broker.stop()
    }

    @Test
    func connectionsPastTheLimitOfThoseNamingNoPaneAreClosedAtOnce() async throws {
        try await client.connect(over: await engine.connectInMemory())
        let broker = AttachBroker(
            socketPath: folder.directory.file("limit.sock"),
            openTimeout: .seconds(3600),
            openingLimit: 1
        )
        try await broker.start()
        let token = await broker.register("pane", AttachBroker.Pane(client: client, session: session))
        let silent = FrameConnection(
            transport: try LocalSocket.dial(broker.socketPath),
            role: .client,
            configuration: .inMemory
        )
        await silent.start()
        #expect(await eventually { broker.connectionsNamingNoPane == 1 })
        let refused = FrameConnection(
            transport: try LocalSocket.dial(broker.socketPath),
            role: .client,
            configuration: .inMemory
        )
        await refused.start()
        #expect(await eventually { await refused.end != nil })
        #expect(await silent.end == nil)
        // The one that waited hangs up: a helper is served again.
        await silent.close()
        #expect(await eventually { broker.connectionsNamingNoPane == 0 })
        let helper = try RunningHelper(socket: broker.socketPath, pane: "pane", token: token)
        #expect(await eventually { helper.written.hasPrefix("\u{1B}cscreen") })
        await terminals.end()
        #expect(await helper.status() == 0)
        await broker.stop()
    }

    @Test
    func helperWithAnotherPanesTokenIsRefused() async throws {
        try await client.connect(over: await engine.connectInMemory())
        try await broker.start()
        _ = await broker.register("pane", AttachBroker.Pane(client: client, session: session))
        let helper = try helper(pane: "pane", token: "not-the-token")
        #expect(await helper.status() == 1)
        #expect(terminals.attaches.isEmpty)
        await broker.stop()
    }
}

/// The helper on pipes, in this process.
final class RunningHelper: Sendable {
    private let input: FileHandle
    private let output = Shared<[UInt8]>([])
    private let run: Task<Int32, Never>

    init(socket: String, pane: String, token: String) throws {
        let typed = Pipe()
        let shown = Pipe()
        input = typed.fileHandleForWriting
        let readEnd = typed.fileHandleForReading.fileDescriptor
        let writeEnd = shown.fileHandleForWriting.fileDescriptor
        let output = output
        shown.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            output.withLock { $0 += [UInt8](data) }
        }
        run = Task {
            let status = await AttachHelper.run(
                socket: socket,
                pane: pane,
                token: token,
                size: TerminalSize(cols: 80, rows: 24),
                input: readEnd,
                output: writeEnd
            )
            // The pipes live until the helper is done with them.
            withExtendedLifetime((typed, shown)) {}
            return status
        }
    }

    /// What the helper wrote so far.
    var written: String { output.withLock { String(validating: $0, as: UTF8.self) ?? "" } }

    func type(_ text: String) throws {
        try input.write(contentsOf: Data(text.utf8))
    }

    func status() async -> Int32 {
        await run.value
    }
}

/// A host platform whose only part that works is the terminals the test plays.
struct PlayedPlatform: HostPlatform {
    let terminals: any HostTerminals
    let system = HostSystem(os: "macos", arch: "aarch64")
    let log: any HostLog = SilentLog()
    let processes: any ProcessRunner = NoProcesses()
    let watcher: (any FolderWatcher)? = nil

    func trash(_ item: URL) throws {
        throw HostError.refused(.notOnThisMachine)
    }
}

private struct NoProcesses: ProcessRunner {
    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: ProcessError.executableNotFound(request.executable)) }
    }
}

/// A session the test plays: each attach gets a snapshot of epoch 1 at offset 0, then what the test sends.
final class PlayedTerminals: HostTerminals {
    private let state: Shared<State>

    /// - Parameter gone: Whether the session is gone from the start, as on a host that restarted.
    init(gone: Bool = false) {
        var state = State()
        state.isGone = gone
        self.state = Shared(state)
    }

    private struct State {
        var attaches: [TerminalAttachParams] = []
        var typed: [UInt8] = []
        var output: [UInt8] = []
        var feeds: [AsyncStream<DataChunk>.Continuation] = []
        var detaches = 0
        /// The session is gone, as after its machine restarted: an attach finds nothing.
        var isGone = false
    }

    var attaches: [TerminalAttachParams] { state.withLock { $0.attaches } }
    var typed: String { state.withLock { String(validating: $0.typed, as: UTF8.self) ?? "" } }
    var detaches: Int { state.withLock { $0.detaches } }

    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch {
        throw .notFound
    }

    func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError) -> any TerminalFeed {
        if state.withLock({ $0.isGone }) { throw .notFound }
        let (chunks, continuation) = AsyncStream.makeStream(of: DataChunk.self)
        let output = state.withLock { state in
            state.attaches.append(params)
            state.typed = []
            state.feeds.append(continuation)
            return state.output
        }
        if let resume = params.resume, resume.epoch == 1 {
            continuation.yield(
                DataChunk(stream: 0, epoch: 1, offset: resume.offset, bytes: Array(output[Int(resume.offset)...]))
            )
        } else {
            continuation.yield(
                DataChunk(stream: 0, epoch: 1, offset: 0, flags: .snapshot, bytes: Array("\u{1B}cscreen".utf8))
            )
        }
        let state = state
        Task {
            for try await chunk in input {
                state.withLock { $0.typed += chunk.bytes }
            }
        }
        return PlayedFeed(chunks: chunks) { state.withLock { $0.detaches += 1 } }
    }

    /// Sends output to the attached clients.
    func send(_ bytes: [UInt8]) async {
        let (feeds, offset) = state.withLock { state in
            defer { state.output += bytes }
            return (state.feeds, state.output.count)
        }
        for feed in feeds {
            feed.yield(DataChunk(stream: 0, epoch: 1, offset: UInt64(offset), bytes: bytes))
        }
    }

    /// Takes the session away without a word to those attached, as a machine that restarts.
    func vanish() {
        state.withLock { $0.isGone = true }
    }

    /// Ends the session.
    func end() async {
        let (feeds, offset) = state.withLock { ($0.feeds, $0.output.count) }
        for feed in feeds {
            feed.yield(DataChunk(stream: 0, epoch: 1, offset: UInt64(offset), flags: .end, bytes: []))
            feed.finish()
        }
    }

    func resize(_ params: TerminalResizeParams) async throws(HostError) {}

    func close(_ session: TerminalSessionID) async throws(HostError) {}

    func list() async -> [TerminalSessionInfo] {
        []
    }

    func signal(_ params: TerminalSignalParams) async throws(HostError) {}

    func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground {
        .prompt
    }

    func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        throw .notFound
    }
}

private struct PlayedFeed: TerminalFeed {
    let chunks: AsyncStream<DataChunk>
    let detached: @Sendable () -> Void

    func resync() async {}

    func detach() async {
        detached()
    }
}
