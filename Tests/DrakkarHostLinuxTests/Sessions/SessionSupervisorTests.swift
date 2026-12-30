import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#endif

/// How the daemon finds and follows its sessions by their sockets: which it meets, which sockets and files it
/// removes, which keep it busy, how it ends them all, and what a client's call to one comes to once it ends.
///
/// The sessions are fakes in the test process that answer on their sockets as `drakkar-host session` does.
@Suite(.hangGuard)
struct SessionSupervisorTests {
    /// The sessions' sockets and the folders of what they were given, in a folder of the test's.
    private struct Folders {
        let temp: TempFolder
        let sessions: String
        let files: String

        init() throws {
            temp = try TempFolder()
            sessions = try temp.folder("s").path
            files = try temp.folder("f").path
        }

        func supervisor() -> SessionSupervisor {
            SessionSupervisor(folder: sessions, oldFiles: files, log: SessionSupervisorTests.quiet)
        }

        func terminals(_ supervisor: SessionSupervisor, keepsFiles: Bool = true) -> SessionTerminals {
            SessionTerminals(
                folder: HostFolder(home: temp.url.path),
                sessions: supervisor,
                pastes: keepsFiles ? PastedFiles(folder: temp.url.appending(path: "files")) : nil,
                log: SessionSupervisorTests.quiet
            )
        }

        func exists(_ path: String) -> Bool {
            access(path, F_OK) == 0
        }
    }

    private static let quiet = DrakkarLog.silent

    @Test func aSessionIsMetByItsSocketAndForgottenWithItsFilesWhenItEnds() async throws {
        let folders = try Folders()
        try folders.temp.write("png", to: "f/s1/1/image.png")
        let later = try await FakeSession.start("s1", in: folders.sessions, startedAt: Timestamp(rawValue: 2000))
        let earlier = try await FakeSession.start("s2", in: folders.sessions, startedAt: Timestamp(rawValue: 1000))
        let supervisor = folders.supervisor()
        let ends = Counter()
        await supervisor.onEnd { ends.add() }

        await supervisor.refresh()
        await supervisor.refresh()
        #expect(await supervisor.running.map(\.sessionId.rawValue) == ["s2", "s1"])
        #expect(await !supervisor.isEmpty)
        #expect(later.received == ["session.hello"])

        await later.end()
        #expect(await eventually { await supervisor.running.map(\.sessionId.rawValue) == ["s2"] })
        #expect(await eventually { ends.value == 1 })
        #expect(!folders.exists(folders.files + "/s1"))
        await earlier.end()
        #expect(await eventually { await supervisor.isEmpty })
    }

    @Test func aSessionTellsWhoseItIsAndOneOfAnOlderBuildServesNoCopies() async throws {
        let folders = try Folders()
        let agent = TerminalAgent(agentID: "pane-1", kind: .claude, sessionID: "a", workspace: nil)
        let ours = try await FakeSession.start(
            "s1",
            in: folders.sessions,
            agent: try JSONValue(encoding: agent),
            servesCopies: true
        )
        let foreign = try await FakeSession.start(
            "s2",
            in: folders.sessions,
            agent: .object(["agentID": .number(7)]),
            servesCopies: true
        )
        let older = try await FakeSession.start("s3", in: folders.sessions)
        let supervisor = folders.supervisor()
        let news = Mutex<[TerminalSessionNews]>([])
        await supervisor.onNews { told in news.withLock { $0.append(told) } }

        await supervisor.refresh()
        let (first, last) = (TerminalSessionID(rawValue: "s1"), TerminalSessionID(rawValue: "s3"))
        #expect(news.withLock { $0 } == [.leftByLastRun(first, agent)])
        #expect(await supervisor.running.count == 3)
        #expect(folders.terminals(supervisor).source(of: first) != nil)
        #expect(folders.terminals(supervisor).source(of: last) == nil)

        await ours.end()
        #expect(await eventually { news.withLock { $0.last } == .ended(first) })
        #expect(folders.terminals(supervisor).source(of: first) == nil)
        await foreign.end()
        await older.end()
    }

    @Test func socketsNobodyListensOnGoWithTheFilesOfSessionsThatEndedWhileNoDaemonRan() async throws {
        let folders = try Folders()
        for name in ["s3.sock", "s4.new", "Notes.sock"] {
            // Left behind by a listener that ended without removing it.
            close(try Descriptors.listener(at: folders.sessions + "/" + name, backlog: 1))
        }
        for session in ["s3", "s5", "s6"] {
            try folders.temp.write("pasted", to: "f/\(session)/1/notes.txt")
        }
        let live = try await FakeSession.start("s6", in: folders.sessions)
        let supervisor = folders.supervisor()

        await supervisor.refresh()
        #expect(!folders.exists(folders.sessions + "/s3.sock"))
        // A session starting listens under this name until it renames it; the other is no session's.
        #expect(folders.exists(folders.sessions + "/s4.new"))
        #expect(folders.exists(folders.sessions + "/Notes.sock"))
        #expect(!folders.exists(folders.files + "/s3"))
        #expect(!folders.exists(folders.files + "/s5"))
        #expect(folders.exists(folders.files + "/s6/1/notes.txt"))
        #expect(await supervisor.running.map(\.sessionId.rawValue) == ["s6"])
        await live.end()
    }

    @Test func aSessionThatTakesNoConnectionKeepsTheDaemonBusyUntilItsSocketGoes() async throws {
        let folders = try Folders()
        let path = folders.sessions + "/s7.sock"
        let held = try Descriptors.fullListener(at: path)
        let supervisor = folders.supervisor()

        await supervisor.refresh()
        #expect(await !supervisor.isEmpty)
        #expect(await supervisor.running.isEmpty)
        #expect(folders.exists(path))

        held.forEach { close($0) }
        unlink(path)
        await supervisor.refresh()
        #expect(await supervisor.isEmpty)
    }

    @Test func endingAllHangsUpEachSessionAndKillsOnlyWhatOutlivesTheHangup() async throws {
        let folders = try Folders()
        let quick = try await FakeSession.start("s1", in: folders.sessions, endsOn: [.hangup])
        let stubborn = try await FakeSession.start("s2", in: folders.sessions, endsOn: [.kill])
        let supervisor = folders.supervisor()
        await supervisor.refresh()

        // The wait runs out for the session that ignores the hangup.
        #expect(await supervisor.endAll(waiting: .seconds(1)))
        #expect(quick.received == ["session.hello", "terminal.signal hangup"])
        #expect(stubborn.received == ["session.hello", "terminal.signal hangup", "terminal.signal kill"])
    }

    @Test func endingAllGoesOnPastASessionThatDoesNotAnswerItsSignals() async throws {
        let folders = try Folders()
        let hung = try await FakeSession.start("s1", in: folders.sessions, holding: [RPCMethod.terminalSignal.name])
        let quick = try await FakeSession.start("s2", in: folders.sessions, endsOn: [.hangup])
        let supervisor = folders.supervisor()
        await supervisor.refresh()

        #expect(await !supervisor.endAll(waiting: .seconds(2)))
        #expect(quick.received == ["session.hello", "terminal.signal hangup"])
        #expect(hung.received == ["session.hello", "terminal.signal hangup", "terminal.signal kill"])
        await hung.end()
    }

    @Test func aDaemonEndingItsSessionsStartsNoNewOne() async throws {
        let folders = try Folders()
        let supervisor = folders.supervisor()
        #expect(await supervisor.endAll(waiting: .seconds(600)))

        let params = TerminalOpenParams(
            cwd: nil,
            command: ["/bin/sh"],
            environment: [:],
            size: SessionCommand.defaultSize
        )
        await #expect(throws: HostError.refused(.stopping)) { try await folders.terminals(supervisor).open(params) }
        #expect(POSIX.names(in: folders.sessions).isEmpty)
    }

    @Test func aPasteOutlivesItsSession() async throws {
        let folders = try Folders()
        let session = try await FakeSession.start("s1", in: folders.sessions)
        let supervisor = folders.supervisor()
        let terminals = folders.terminals(supervisor)
        let id = TerminalSessionID(rawValue: "s1")

        let first = try await terminals.paste([1, 2, 3], named: "image.png", into: id)
        let second = try await terminals.paste([4], named: "../image.png", into: id)
        #expect(first != second)
        for path in [first, second] {
            #expect(path.contains("/files/chat_files/"))
            #expect(path.hasSuffix("/image.png"))
        }
        #expect(try POSIX.readAll(first) == [1, 2, 3])
        #expect(try POSIX.readAll(second) == [4])
        await #expect(throws: HostError.notFound) {
            try await terminals.paste([5], named: "image.png", into: TerminalSessionID(rawValue: "s9"))
        }

        await session.end()
        #expect(await eventually { await supervisor.isEmpty })
        #expect(folders.exists(first) && folders.exists(second))
    }

    @Test func aDaemonWithoutAFolderForPastesRefusesThem() async throws {
        let folders = try Folders()
        let session = try await FakeSession.start("s1", in: folders.sessions)
        let terminals = folders.terminals(folders.supervisor(), keepsFiles: false)

        await #expect(throws: HostError.refused(.notOnThisMachine)) {
            try await terminals.paste([1], named: "image.png", into: TerminalSessionID(rawValue: "s1"))
        }
        await session.end()
    }

    @Test func aSessionsRefusalReachesTheClientAndACallItLeftUnansweredEndsWithIt() async throws {
        let folders = try Folders()
        let session = try await FakeSession.start(
            "s1",
            in: folders.sessions,
            refusing: [RPCMethod.terminalResize.name: .conflict],
            holding: [RPCMethod.terminalForeground.name]
        )
        let terminals = folders.terminals(folders.supervisor())
        let id = TerminalSessionID(rawValue: "s1")

        await #expect(throws: HostError.conflict) {
            try await terminals.resize(TerminalResizeParams(sessionId: id, size: SessionCommand.defaultSize))
        }
        let asking = Task { try await terminals.foreground(of: id) }
        #expect(await eventually { session.received.contains(RPCMethod.terminalForeground.name) })
        await session.end()
        await #expect(throws: HostError.notFound) { try await asking.value }
        await #expect(throws: HostError.notFound) { try await terminals.close(id) }
    }
}

/// How many times something happened, counted from any task.
private final class Counter: Sendable {
    private let count = Mutex(0)

    var value: Int { count.withLock { $0 } }

    func add() {
        count.withLock { $0 += 1 }
    }
}

/// A session in the test process, which answers the daemons on its socket as `drakkar-host session` does: the
/// handshake, and every other call with an empty result unless told to refuse it or to leave it unanswered.
private final class FakeSession: Sendable {
    /// The methods the session was called with, in order; a signal with its name, `terminal.signal hangup`.
    var received: [String] { calls.withLock { $0 } }

    private let path: String
    private let server: UnixSocketServer
    private let hello: SessionHello
    private let endsOn: Set<TerminalSignal>
    private let refusals: [String: HostError]
    private let held: Set<String>
    private let calls = Mutex<[String]>([])
    private let connections = Mutex<[FrameConnection]>([])

    private init(
        path: String,
        server: UnixSocketServer,
        hello: SessionHello,
        endsOn: Set<TerminalSignal>,
        refusals: [String: HostError],
        held: Set<String>
    ) {
        self.path = path
        self.server = server
        self.hello = hello
        self.endsOn = endsOn
        self.refusals = refusals
        self.held = held
    }

    /// Listens at `<folder>/<id>.sock` and answers there.
    ///
    /// The session ends on the signals in `endsOn`, as its program would, refuses the methods in `refusing` with
    /// their errors and never answers those in `holding`.
    static func start(
        _ id: String,
        in folder: String,
        startedAt: Timestamp = Timestamp(rawValue: 0),
        endsOn: Set<TerminalSignal> = [],
        refusing: [String: HostError] = [:],
        holding: Set<String> = [],
        agent: JSONValue? = nil,
        servesCopies: Bool? = nil
    ) async throws -> FakeSession {
        let path = folder + "/" + id + ".sock"
        let hello = SessionHello(
            sessionProtocolVersion: SessionProtocol.version,
            id: id,
            build: "test",
            // No such process: the daemon waits for the end of the session's process before it tells of the end.
            pid: Int32.max,
            programPid: Int32.max,
            startedAt: startedAt,
            servesCopies: servesCopies,
            agent: agent
        )
        let session = FakeSession(
            path: path,
            server: try await UnixSocketServer.listen(at: path),
            hello: hello,
            endsOn: endsOn,
            refusals: refusing,
            held: holding
        )
        Task {
            for await transport in session.server.connections {
                await session.serve(transport)
            }
        }
        return session
    }

    /// Ends as a session whose program ended: its socket goes, then its connections once its answers went out.
    func end() async {
        await server.close()
        removeSocket(path, ifStill: server.identity)
        for connection in connections.withLock({ $0 }) {
            await connection.close(flushingWithin: .seconds(600))
        }
    }

    private func serve(_ transport: SocketTransport) async {
        let connection = FrameConnection(transport: transport, role: .host, configuration: .inMemory)
        connections.withLock { $0.append(connection) }
        await connection.start()
        Task {
            for await message in connection.rpcMessages {
                await answer(message, on: connection)
            }
        }
    }

    private func answer(_ message: [UInt8], on connection: FrameConnection) async {
        guard case .request(let id, let method) = try? RPCEnvelope(json: message) else { return }
        let signal = (try? RPCCoding.decode(RPCRequest<TerminalSignalParams>.self, from: message))?.params.signal
        calls.withLock { $0.append(signal.map { method + " " + $0.rawValue } ?? method) }
        guard !held.contains(method) else { return }
        let reply: [UInt8]?
        if method == RPCMethod.sessionHello.name {
            reply = try? RPCCoding.encode(RPCSuccess(id: id, result: hello))
        } else if let refusal = refusals[method] {
            reply = try? RPCCoding.encode(RPCFailure(id: id, error: RPCErrorObject(refusal)))
        } else {
            reply = try? RPCCoding.encode(RPCSuccess(id: id, result: Empty()))
        }
        if let reply { try? connection.sendRPC(reply) }
        if let signal, endsOn.contains(signal) { await end() }
    }
}
