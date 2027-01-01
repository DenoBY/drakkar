import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Glibc
import Synchronization
import Testing

@testable import DrakkarHostLinux

@Suite(.hangGuard)
struct SessionTerminalSourceTests {
    @Test(arguments: TerminalSourceContract.all)
    func sessionKeepsTheContract(contract: TerminalSourceContract) async throws {
        let terminal = try await PlayedSession()
        try await contract.check(terminal)
        await terminal.finish()
    }

    @Test func onlyAnAttachedClientTakesTheAnswersFromTheSession() async throws {
        let terminal = try await PlayedSession()
        let copy = try #require(await terminal.source.openCopy())
        _ = await copy.next()
        let query = "\u{1B}[5n"
        let answer = "\u{1B}[0n"
        await terminal.print(query)
        #expect(await eventually { terminal.typedSoFar == answer })
        let client = try await terminal.attach()
        await terminal.print(query)
        #expect(await copy.output(of: 2 * query.utf8.count) == query + query)
        try await client.detach()
        await terminal.print(query)
        #expect(await eventually { terminal.typedSoFar == answer + answer })
        await terminal.finish()
    }

    @Test func sizeIsGivenBackWhenItsDaemonGoesAndTheClientsGetTheScreenAgain() async throws {
        let terminal = try await PlayedSession()
        let window = TerminalSize(cols: 100, rows: 30)
        let client = try await terminal.attach(window)
        #expect(await eventually { client.snapshots == 1 })
        let daemon = try await terminal.connectDaemon()
        daemon.source.hold(TerminalSize(cols: 49, rows: 40))
        #expect(await eventually { await terminal.programSize().cols == 49 })
        await terminal.resizeWindow(window)
        #expect(client.snapshots == 1)
        await daemon.connection.close()
        #expect(await eventually { await terminal.programSize() == window })
        #expect(await eventually { client.snapshots == 2 })
        await terminal.finish()
    }

    @Test func copyBehindGetsAScreenAndHoldsUpNeitherTheProgramNorAClient() async throws {
        let terminal = try await PlayedSession()
        let copy = try #require(await terminal.source.openCopy())
        let client = try await terminal.attach()
        let line = String(repeating: "a", count: 99) + "\n"
        let lines = 3 * TerminalCopyLimits.queuedOutput / line.utf8.count
        for _ in 0..<lines { await terminal.print(line) }
        await terminal.print("end")
        #expect(await eventually { client.lastWords.contains("end") })
        var (snapshots, bytes) = (0, 0)
        var tail = ""
        while !tail.contains("end"), let piece = await copy.next() {
            switch piece {
            case .snapshot(let scope, let screen, _):
                #expect(scope == .screen)
                (snapshots, tail) = (snapshots + 1, String(validating: screen, as: UTF8.self) ?? "")
            case .output(let more):
                bytes += more.count
                tail = String(validating: more, as: UTF8.self) ?? ""
            case .resized: Issue.record("a size nobody asked for")
            case .gap: tail = ""
            }
        }
        #expect(snapshots > 0)
        #expect(bytes <= 2 * TerminalCopyLimits.queuedOutput)
        await terminal.finish()
    }

    @Test(arguments: [false, true])
    func screenAtTheEndIsForACopyThatMissedOutputAlone(isBehind: Bool) async throws {
        let session = try await AnsweringSession(.dropsWhenLaggingToRelay)
        let copy = try #require(await session.source.openCopy())
        if !isBehind {
            try session.send(.screen, epoch: 1)
            #expect(await copy.next() == .snapshot(.screen, [1], AnsweringSession.size))
        }
        copy.requestSnapshot(.scrollback)
        #expect(await eventually { session.asked == [true] })
        try session.send(.screen, epoch: 2, flags: [.snapshot, .lastScreen])
        try session.end()
        if isBehind { #expect(await copy.next() == .snapshot(.screen, [2], AnsweringSession.size)) }
        #expect(await copy.next() == nil)
    }

    @Test func copyWhoseQueueIsFullAsksForAScreenInItsPlace() async throws {
        let session = try await AnsweringSession()
        let copy = try #require(await session.source.openCopy())
        try session.send(.screen, epoch: 1)
        let count = TerminalCopyLimits.queuedOutput / SessionCopyChunk.mostContent + 1
        for number in 0..<count { try session.print(number, epoch: 1) }
        #expect(await eventually { session.asked == [false] })
        session.answer(after: 1)
        try session.send(.screen, epoch: 2, at: UInt64(count * SessionCopyChunk.mostContent))
        #expect(await copy.next() == .gap)
        #expect(await copy.next() == .snapshot(.screen, [2], AnsweringSession.size))
        #expect(session.asked == [false])
    }

    @Test func sizeOnlyASnapshotTellsStandsBeforeIt() async throws {
        let session = try await AnsweringSession()
        let copy = try #require(await session.source.openCopy())
        try session.send(.screen, epoch: 1)
        #expect(await copy.next() == .snapshot(.screen, [1], AnsweringSession.size))
        copy.requestSnapshot(.scrollback)
        #expect(await eventually { session.asked == [true] })
        session.answer(after: 1)
        let size = TerminalSize(cols: 90, rows: 30)
        try session.send(.scrollback, epoch: 2, size: size)
        #expect(await copy.next() == .resized(size))
        #expect(await copy.next() == .snapshot(.scrollback, [2], size))
    }

    @Test func sessionOfAnOlderBuildAnswersATailWithAllItHas() async throws {
        let session = try await AnsweringSession()
        let copy = try #require(await session.source.openCopy())
        try session.send(.screen, epoch: 1)
        #expect(await copy.next() == .snapshot(.screen, [1], AnsweringSession.size))
        copy.requestSnapshot(.tail(rows: 9))
        #expect(await eventually { session.asked == [true] })
        session.answer(after: 1)
        // It sends nothing on between the request and the snapshot, so its place tells of a gap.
        try session.send(.scrollback, epoch: 2, at: 7)
        #expect(await copy.next() == .gap)
        #expect(await copy.next() == .snapshot(.scrollback, [2], AnsweringSession.size))
    }

    @Test(arguments: [false, true])
    func scrollbackThatGaveWayToAScreenIsAskedForAgain(answersLater: Bool) async throws {
        let session = try await AnsweringSession()
        let copy = try #require(await session.source.openCopy())
        try session.send(.screen, epoch: 1)
        #expect(await copy.next() == .snapshot(.screen, [1], AnsweringSession.size))
        copy.requestSnapshot(.scrollback)
        #expect(await eventually { session.asked == [true] })
        if answersLater { try session.send(.screen, epoch: 2) }
        session.answer(after: 1)
        if !answersLater {
            session.source.write([1])
            #expect(await eventually { session.isTyped })
            try session.send(.screen, epoch: 2)
        }
        #expect(await eventually { session.asked == [true, true] })
        session.answer(after: 2)
        try session.send(.scrollback, epoch: 3)
        #expect(await copy.next() == .snapshot(.scrollback, [3], AnsweringSession.size))
        #expect(session.asked == [true, true])
    }

    @Test func chunkCarriesItsSizeAndItsPart() {
        let size = TerminalSize(cols: 300, rows: 7)
        for scope in [TerminalSnapshotScope.screen, .tail(rows: 1), .tail(rows: 70_000), .scrollback] {
            for isLast in [false, true] {
                let chunk = SessionCopyChunk(size: size, scope: scope, isLastPart: isLast, content: [1, 2, 3])
                #expect(SessionCopyChunk(bytes: chunk.bytes) == chunk)
            }
        }
        #expect(SessionCopyChunk(bytes: [0, 0, 1]) == nil)
        #expect(SessionCopyChunk(bytes: [5, 0, 80, 0, 24, 0]) == nil)
    }
}

private final class AnsweringSession: Sendable {
    static let size = TerminalSize(cols: 80, rows: 24)
    private static let stream: UInt32 = 5

    let source: SessionTerminalSource
    private let connection: FrameConnection
    private let state = Mutex((asked: [Bool](), waiting: [RequestID](), isTyped: false))

    init(_ policy: OutboundQueue.StreamPolicy = .reliable) async throws {
        let (client, host) = InMemoryTransport.pair()
        connection = FrameConnection(transport: host, role: .host, configuration: .inMemory)
        await connection.start()
        await connection.open(Self.stream, policy: policy)
        let daemon = FrameConnection(transport: client, role: .client, configuration: .inMemory)
        await daemon.start()
        let link = SessionLink(connection: daemon)
        await link.start()
        source = SessionTerminalSource(of: TerminalSessionID(rawValue: "s1"), link: link)
        let messages = connection.rpcMessages
        Task { [weak self] in for await message in messages { self?.take(message) } }
    }

    var asked: [Bool] { state.withLock { $0.asked } }
    var isTyped: Bool { state.withLock { $0.isTyped } }

    private func take(_ message: [UInt8]) {
        guard case .request(let id, let method) = try? RPCEnvelope(json: message) else { return }
        if method == RPCMethod.sessionCopy.name {
            reply(to: id, TerminalAttachment(streamId: Self.stream))
        } else if method == RPCMethod.sessionType.name {
            state.withLock { $0.isTyped = true }
            reply(to: id, Empty())
        } else if let request = try? RPCCoding.decode(RPCRequest<SessionCopySnapshotParams>.self, from: message) {
            state.withLock { state in
                state.asked.append(request.params.withScrollback)
                state.waiting.append(id)
            }
        }
    }

    func answer(after epoch: UInt32) {
        guard let id = state.withLock({ $0.waiting.popLast() }) else { return }
        reply(to: id, SessionCopySnapshotAsked(epochBefore: epoch))
    }

    private func reply(to id: RequestID, _ result: some Codable & Sendable) {
        guard let json = try? RPCCoding.encode(RPCSuccess(id: id, result: result)) else { return }
        try? connection.sendRPC(json)
    }

    func send(
        _ scope: TerminalSnapshotScope,
        epoch: UInt32,
        at offset: UInt64 = 0,
        flags: DataFlags = .snapshot,
        size: TerminalSize = AnsweringSession.size
    ) throws {
        let part = SessionCopyChunk(size: size, scope: scope, isLastPart: true, content: [UInt8(epoch)])
        try connection.send(
            DataChunk(stream: Self.stream, epoch: epoch, offset: offset, flags: flags, bytes: part.bytes)
        )
    }

    func print(_ number: Int, epoch: UInt32) throws {
        let content = [UInt8](repeating: 0x61, count: SessionCopyChunk.mostContent)
        let offset = UInt64(number * content.count)
        let bytes = SessionCopyChunk(size: Self.size, content: content).bytes
        try connection.send(DataChunk(stream: Self.stream, epoch: epoch, offset: offset, bytes: bytes))
    }

    func end() throws {
        try connection.send(DataChunk(stream: Self.stream, offset: 0, flags: .end, bytes: []))
    }
}

private final class PlayedSession: PlayedTerminal {
    struct Daemon {
        let source: SessionTerminalSource
        let link: SessionLink
        let connection: FrameConnection
    }

    private static let id = TerminalSessionID(rawValue: "s1")

    let source: any TerminalSource
    private let daemon: Daemon
    private let answers: SessionAnswers
    private let session: TerminalSession
    private let pty: PseudoTerminal
    private let program: Int32
    private let typed = Mutex<[UInt8]>([])
    private let typing: Task<Void, Never>
    private let hasFinished = Mutex(false)

    init() async throws {
        let size = TerminalSize(cols: 120, rows: 40)
        let pty = try PseudoTerminal.open(size: size)
        let session = try TerminalSession(size: size, pty: pty)
        let program = Glibc.open(pty.terminal, O_RDWR | O_NOCTTY | O_CLOEXEC)
        try #require(program >= 0)
        var modes = termios()
        tcgetattr(program, &modes)
        cfmakeraw(&modes)
        tcsetattr(program, TCSANOW, &modes)
        (self.pty, self.session, self.program) = (pty, session, program)
        let hello = SessionHello(
            sessionProtocolVersion: SessionProtocol.version,
            id: Self.id.rawValue,
            build: "test",
            pid: Int32.max,
            programPid: Int32.max,
            startedAt: Timestamp(rawValue: 0),
            servesCopies: true
        )
        answers = SessionAnswers(hello: hello, session: session, pty: pty, programPid: Int32.max)
        daemon = try await Self.connect(to: answers)
        source = daemon.source
        typing = Task { await session.writeInput() }
    }

    private static func connect(to answers: SessionAnswers) async throws -> Daemon {
        let (client, host) = InMemoryTransport.pair()
        await answers.serve(host)
        let connection = FrameConnection(transport: client, role: .client, configuration: .inMemory)
        await connection.start()
        let link = SessionLink(connection: connection)
        await link.start()
        let hello = SessionHelloParams(sessionProtocolVersion: SessionProtocol.version, holdsLastScreen: true)
        _ = try await link.call(.sessionHello, hello)
        return Daemon(source: SessionTerminalSource(of: id, link: link), link: link, connection: connection)
    }

    func connectDaemon() async throws -> Daemon { try await Self.connect(to: answers) }

    func attach(_ size: TerminalSize = TerminalSize(cols: 120, rows: 40)) async throws -> AttachedClient {
        let params = TerminalAttachParams(sessionId: Self.id, resume: nil, size: size, inputStream: 0)
        return AttachedClient(try await daemon.link.attach(params), link: daemon.link)
    }

    func print(_ text: String) async { await session.take(Array(text.utf8)) }

    func resizeWindow(_ size: TerminalSize) async {
        _ = try? await daemon.link.call(.terminalResize, TerminalResizeParams(sessionId: Self.id, size: size))
    }

    var typedSoFar: String {
        var (waiting, buffer) = (Int32(0), [UInt8](repeating: 0, count: 4096))
        _ = ioctl(program, UInt(FIONREAD), &waiting)
        let count = waiting > 0 ? read(program, &buffer, buffer.count) : 0
        return typed.withLock { typed in
            typed += buffer.prefix(max(count, 0))
            return String(validating: typed, as: UTF8.self) ?? ""
        }
    }

    func typedText() async -> String { typedSoFar }

    func programSize() async -> TerminalSize {
        var size = winsize()
        _ = ioctl(program, UInt(TIOCGWINSZ), &size)
        return TerminalSize(cols: size.ws_col, rows: size.ws_row)
    }

    func finish() async {
        let isFirst = hasFinished.withLock { finished in
            defer { finished = true }
            return !finished
        }
        guard isFirst else { return }
        await session.end()
        await typing.value
        await answers.close(flushingWithin: .seconds(60))
        (source as? SessionTerminalSource)?.finish()
        close(program)
        pty.close()
    }
}

private final class AttachedClient: Sendable {
    private struct Seen {
        var epochs: Set<UInt32> = []
        var last: [UInt8] = []
    }

    private let seen = Mutex(Seen())
    private let link: SessionLink
    private let stream: UInt32

    init(_ attachment: SessionAttachment, link: SessionLink) {
        self.link = link
        stream = attachment.stream
        let chunks = attachment.streams.inbound
        Task { [weak self] in
            do {
                for try await chunk in chunks { self?.take(chunk) }
            } catch {}
        }
    }

    var snapshots: Int { seen.withLock { $0.epochs.count } }
    var lastWords: String { seen.withLock { String(validating: $0.last, as: UTF8.self) ?? "" } }

    private func take(_ chunk: DataChunk) {
        seen.withLock { seen in
            if chunk.flags.contains(.snapshot) { seen.epochs.insert(chunk.epoch) }
            if !chunk.bytes.isEmpty { seen.last = chunk.bytes }
        }
    }

    func detach() async throws {
        let session = TerminalSessionID(rawValue: "s1")
        _ = try await link.call(.terminalDetach, TerminalDetachParams(sessionId: session, streamId: stream))
    }
}
