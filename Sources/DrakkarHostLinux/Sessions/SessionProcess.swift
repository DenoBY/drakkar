import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// `drakkar-host session <id> … -- <program> [arguments…]`: one session, a process of its own that runs the
/// program on a pseudo-terminal and that the daemon meets on its socket, `sessions/<id>.sock`.
///
/// The session lives as long as its program: a daemon that ends, gives way to a newer one or is killed does not
/// touch it, and the next daemon finds it by its socket. The terminal is read always, clients or none, into a
/// headless terminal that gives an attaching client the screen (`TerminalSession`).
package enum SessionProcess {
    /// How long a read of the terminal waits before it looks whether the program ended.
    static let readWait: Duration = .milliseconds(200)

    /// How long the session's last output and the end of its streams may take to reach the daemons, before the
    /// session leaves.
    static let flushWait: Duration = .seconds(2)

    /// Runs the session to the end of its program.
    ///
    /// - Parameters:
    ///   - command: The session's id, folder, size and program.
    ///   - build: The build of this binary, which the session tells the daemon.
    /// - Returns: The program's exit status; 1 when the session could not start.
    package static func run(_ command: SessionCommand, build: String) async -> Int32 {
        let id = command.id
        // A session of its own: a signal to the group of whoever started it does not reach it.
        setsid()
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        let folder: HostFolder
        do {
            folder = try HostFolder.ofCurrentUser()
        } catch {
            POSIX.writeAll(STDERR_FILENO, Array("drakkar-host: \(ErrorText.of(error))\n".utf8))
            return 1
        }
        let platform = LinuxPlatform(logFile: try? folder.logFile(), process: "session")
        let log = platform.log
        let socket: String
        let own: OwnProcesses
        do {
            socket = try folder.runFolder() + "/sessions/\(id).sock"
            own = try folder.ownProcesses()
        } catch {
            log.error("session \(id) failed", error: error)
            return 1
        }
        switch Result(catching: { () throws(UnixSocketError) in try UnixSocket.dial(socket) }) {
        case .success(let (descriptor, _)):
            POSIX.closeDescriptor(descriptor)
            log.error("session \(id) already runs.")
            return 1
        case .failure(.absent):
            // One a session that ended without removing it left behind.
            unlink(socket)
        case .failure(let error):
            log.error("session \(id) failed", error: error)
            return 1
        }
        // Before the socket: the program inherits nothing of it.
        let pty: PseudoTerminal
        let session: TerminalSession
        let programPid: pid_t
        do {
            pty = try PseudoTerminal.open(size: command.size)
            session = try TerminalSession(size: command.size, pty: pty)
            var options = Spawn.Options()
            options.directory = command.cwd
            options.terminal = pty.terminal
            programPid = try Spawn.start(command.program, environment: nil, options: options)
        } catch {
            log.error("session \(id) failed", error: error)
            return 1
        }
        // Listening before it has its name, as the daemon's socket does: between bind and listen a daemon that dials
        // it is refused, takes it for a socket nobody listens on and removes it, and the session is never met.
        let draft = String(socket.dropLast(".sock".count)) + ".new"
        unlink(draft)
        let server: UnixSocketServer
        do {
            server = try await UnixSocketServer.listen(at: draft, knowing: own.mayReachSessions)
        } catch {
            log.error("session \(id) failed", error: error)
            kill(-programPid, SIGHUP)
            return 1
        }
        guard rename(draft, socket) == 0 else {
            log.error("session \(id) failed", error: SystemError("rename", path: socket))
            await server.close()
            unlink(draft)
            kill(-programPid, SIGHUP)
            return 1
        }
        let hello = SessionHello(
            sessionProtocolVersion: SessionProtocol.version,
            id: id.rawValue,
            build: build,
            pid: getpid(),
            programPid: programPid,
            startedAt: Timestamp(Date()),
            servesCopies: true
        )
        let answers = SessionAnswers(hello: hello, session: session, pty: pty, programPid: programPid)
        Task {
            await answers.serveDaemons(of: server, log: log)
        }
        // Closing the session's pane ends its program with SIGHUP, as a terminal's would.
        Signals.handle([SIGHUP, SIGTERM, SIGINT]) { number in _ = kill(-programPid, number) }
        log.info("session \(id) runs \(command.program[0]) as \(programPid)")
        let exited = Flag()
        let reading = Task { await read(pty, into: session, until: exited) }
        Task { await session.writeInput() }
        let status = await Spawn.exit(of: programPid)
        exited.raise()
        await reading.value
        await session.end()
        // No daemon meets the session again while its last output goes out: the socket goes first.
        await server.close()
        removeSocket(socket, ifStill: server.identity)
        await answers.close(flushingWithin: flushWait)
        pty.close()
        log.info("session \(id) ended: \(status)")
        return status
    }

    /// Reads the terminal into the session until every holder of the program's end closed it, or the program
    /// ended and nothing more comes: a process the program left behind may hold the terminal for ever.
    private static func read(_ pty: PseudoTerminal, into session: TerminalSession, until exited: Flag) async {
        let lane = BlockingLane()
        let wait = readWait
        reading: while true {
            switch await lane.run({ pty.readBlocking(waitingAtMost: wait) }) ?? .closed {
            case .bytes(let bytes):
                await session.take(bytes)
            case .idle where exited.isRaised, .closed:
                break reading
            case .idle:
                continue
            }
        }
        await lane.shutDown()
    }
}

/// A flag one task raises and another reads.
private final class Flag: Sendable {
    private let value = Atomic(false)

    var isRaised: Bool { value.load(ordering: .acquiring) }

    func raise() {
        value.store(true, ordering: .releasing)
    }
}

/// Answers the daemons that connect to a session: the handshake and the calls of its terminal.
actor SessionAnswers {
    private var hello: SessionHello
    let session: TerminalSession
    let pty: PseudoTerminal
    let programPid: pid_t
    private var connections: [ObjectIdentifier: FrameConnection] = [:]

    init(hello: SessionHello, session: TerminalSession, pty: PseudoTerminal, programPid: pid_t) {
        self.hello = hello
        self.session = session
        self.pty = pty
        self.programPid = programPid
    }

    func serveDaemons(of server: UnixSocketServer, log: DrakkarLog) async {
        var lastRefused: Int32?
        for await transport in server.connections {
            if transport.isKnown {
                await serve(transport)
                continue
            }
            await transport.close()
            guard transport.peer != lastRefused else { continue }
            lastRefused = transport.peer
            log.error("Session \(hello.id) refused process \(transport.peer): it is not the daemon.")
        }
    }

    func serve(_ transport: any HostTransport) async {
        let connection = FrameConnection(transport: transport, role: .host, configuration: .inMemory)
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        await connection.start()
        let session = session
        Task {
            for await stream in connection.laggingStreams {
                await session.resync(stream, on: connection)
            }
        }
        Task {
            for await message in connection.rpcMessages {
                await self.answer(message, on: connection)
            }
            await session.forget(connection)
            self.forget(key)
        }
    }

    private func answer(_ message: [UInt8], on connection: FrameConnection) async {
        guard case .request(let id, let method) = try? RPCEnvelope(json: message) else { return }
        let reply: [UInt8]?
        do {
            // The program ended: the session only lets its last output go out before it leaves.
            let isAnsweredWhileOutputIsParsed = [RPCMethod.sessionHello.name, RPCMethod.sessionType.name].contains(
                method
            )
            if !isAnsweredWhileOutputIsParsed, await session.hasEnded { throw HostError.notFound }
            if let result = try await answer(method, message, on: connection) {
                reply = try Self.success(id, result)
            } else {
                let error = RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
                reply = try RPCCoding.encode(RPCFailure(id: id, error: error))
            }
        } catch let error as HostError {
            reply = try? RPCCoding.encode(RPCFailure(id: id, error: RPCErrorObject(error)))
        } catch let error as RPCErrorObject {
            reply = try? RPCCoding.encode(RPCFailure(id: id, error: error))
        } catch {
            reply = try? RPCCoding.encode(RPCFailure(id: id, error: RPCErrorObject(.internal)))
        }
        if let reply { try? connection.sendRPC(reply) }
    }

    /// The result of a call, `nil` for a method the session does not know.
    private func answer(_ method: String, _ message: [UInt8], on connection: FrameConnection) async throws
        -> (any Codable & Sendable)?
    {
        switch method {
        case RPCMethod.sessionHello.name:
            return try await hello(params(SessionHelloParams.self, message), on: connection)
        case RPCMethod.terminalAttach.name:
            return try await session.attach(try params(TerminalAttachParams.self, message), on: connection)
        case RPCMethod.terminalDetach.name:
            await session.detach(try params(TerminalDetachParams.self, message).streamId, on: connection)
            return Empty()
        case RPCMethod.sessionResync.name:
            await session.resync(try params(SessionResyncParams.self, message).streamId, on: connection)
            return Empty()
        case RPCMethod.terminalResize.name:
            await session.resize(try params(TerminalResizeParams.self, message).size)
            return Empty()
        case RPCMethod.terminalClose.name:
            kill(-programPid, SIGHUP)
            return Empty()
        case RPCMethod.terminalSignal.name:
            send(try params(TerminalSignalParams.self, message).signal)
            return Empty()
        case RPCMethod.terminalForeground.name:
            return foreground
        default:
            return try await answerCopies(method, message, on: connection)
        }
    }

    private func answerCopies(_ method: String, _ message: [UInt8], on connection: FrameConnection) async throws
        -> (any Codable & Sendable)?
    {
        switch method {
        case RPCMethod.sessionType.name:
            session.type(Array(try params(SessionTypeParams.self, message).bytes))
        case RPCMethod.sessionHold.name:
            if let size = try params(SessionHoldParams.self, message).size {
                await session.hold(size, for: connection)
            } else {
                await session.release(from: connection)
            }
        case RPCMethod.sessionCopy.name:
            return try await session.copy(on: connection)
        case RPCMethod.sessionCopySnapshot.name:
            let asked = try params(SessionCopySnapshotParams.self, message)
            let epoch = try await session.requestSnapshot(asked.scope, of: asked.streamId, on: connection)
            return SessionCopySnapshotAsked(epochBefore: epoch)
        case RPCMethod.sessionAgent.name:
            hello.agent = try params(SessionAgentParams.self, message).agent
        default:
            return nil
        }
        return Empty()
    }

    /// Meets a daemon: the session's streams to it get their last screen if it holds it for its clients.
    private func hello(_ params: SessionHelloParams, on connection: FrameConnection) async -> SessionHello {
        if params.holdsLastScreen == true { await session.sendLastScreen(on: connection) }
        return hello
    }

    /// Sends `signal` to the group in front of the terminal and to the program's own; an interrupt is the terminal's
    /// ^C, for the group in front alone: the program's copy came after the shell had gone on past the job it stopped,
    /// and broke the command it ran next, such as a `read`.
    private func send(_ signal: TerminalSignal) {
        let number = Self.number(of: signal)
        if let front = pty.foregroundGroup, front != programPid {
            kill(-front, number)
            if signal == .interrupt { return }
        }
        kill(-programPid, number)
    }

    /// What runs in front of the terminal: the group in front, unless it is the program's own.
    private var foreground: TerminalForeground {
        guard let front = pty.foregroundGroup, front != programPid else { return .prompt }
        let arguments = (try? POSIX.readAll("/proc/\(front)/cmdline"))
            .map { bytes in bytes.split(separator: 0).compactMap { String(validating: $0, as: UTF8.self) } }
        return .program(TerminalProgram(pid: front, arguments: arguments ?? []))
    }

    private static func number(of signal: TerminalSignal) -> Int32 {
        switch signal {
        case .hangup: SIGHUP
        case .interrupt: SIGINT
        case .terminate: SIGTERM
        case .kill: SIGKILL
        }
    }

    private static func success<Result: Codable & Sendable>(_ id: RequestID, _ result: Result) throws -> [UInt8] {
        try RPCCoding.encode(RPCSuccess(id: id, result: result))
    }

    private func params<Params: Codable & Sendable>(_ type: Params.Type, _ message: [UInt8]) throws -> Params {
        try RPCCoding.decode(RPCRequest<Params>.self, from: message).params
    }

    private func forget(_ key: ObjectIdentifier) {
        connections[key] = nil
    }

    /// Closes the daemons' connections once what they were sent went out, the program's last output and the
    /// ends of its streams, or once `limit` passed.
    func close(flushingWithin limit: Duration) async {
        await withTaskGroup { group in
            for connection in connections.values {
                group.addTask { await connection.close(flushingWithin: limit) }
            }
        }
    }
}
