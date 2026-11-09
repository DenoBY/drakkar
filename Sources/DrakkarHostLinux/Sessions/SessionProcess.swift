import DrakkarProtocol
import Logging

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

/// `drakkar-host session <id> -- <program> [arguments…]`: one session, a process of its own that runs the
/// program and that the daemon meets on its socket, `sessions/<id>.sock`.
///
/// The session lives as long as its program: a daemon that ends, gives way to a newer one or is killed does not
/// touch it, and the next daemon finds it by its socket. The program has no terminal yet: its input and output
/// are `/dev/null`.
package enum SessionProcess {
    /// Runs the session to the end of its program.
    ///
    /// - Parameters:
    ///   - id: The session's id.
    ///   - program: The program and its arguments, a name looked up on `PATH` or a path.
    ///   - build: The build of this binary, which the session tells the daemon.
    /// - Returns: The program's exit status; 1 when the session could not start.
    package static func run(id: SessionID, program: [String], build: String) async -> Int32 {
        // A session of its own: a signal to the group of whoever started it does not reach it.
        setsid()
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        let folder: HostFolder
        do {
            folder = try HostFolder.ofCurrentUser()
        } catch {
            POSIX.writeAll(STDERR_FILENO, Array("drakkar-host: \(error)\n".utf8))
            return 1
        }
        let platform = LinuxPlatform(logFile: try? folder.logFile(), process: "session")
        let logger = platform.logger
        let socket: String
        do {
            socket = try folder.runFolder() + "/sessions/\(id).sock"
        } catch {
            logger.error("session \(id): \(error)")
            return 1
        }
        switch Result(catching: { () throws(UnixSocketError) in try UnixSocket.dial(socket) }) {
        case .success(let (descriptor, _)):
            POSIX.closeDescriptor(descriptor)
            logger.error("session \(id) already runs.")
            return 1
        case .failure(.absent):
            // One a session that ended without removing it left behind.
            unlink(socket)
        case .failure(let error):
            logger.error("session \(id): \(error)")
            return 1
        }
        // Before the socket: the program inherits nothing of it.
        let programPid: pid_t
        do {
            programPid = try Spawn.start(program)
        } catch {
            logger.error("session \(id): \(error)")
            return 1
        }
        let server: UnixSocketServer
        do {
            server = try await UnixSocketServer.listen(at: socket)
        } catch {
            logger.error("session \(id): \(error)")
            kill(programPid, SIGHUP)
            return 1
        }
        let hello = SessionHello(
            sessionProtocolVersion: SessionProtocol.version,
            id: id.rawValue,
            build: build,
            pid: getpid(),
            programPid: programPid,
            startedAt: Timestamp(Date())
        )
        let answers = SessionAnswers(hello: hello)
        Task {
            for await transport in server.connections {
                await answers.serve(transport)
            }
        }
        // Closing the session's pane ends its program with SIGHUP, as a terminal's would.
        Signals.handle([SIGHUP, SIGTERM, SIGINT]) { number in _ = kill(programPid, number) }
        logger.info("session \(id) runs \(program[0]) as \(programPid)")
        let status = await Spawn.exit(of: programPid)
        await server.close()
        removeSocket(socket, ifStill: server.identity)
        logger.info("session \(id) ended: \(status)")
        return status
    }
}

/// Answers the daemons that connect to a session.
private actor SessionAnswers {
    let hello: SessionHello
    private var connections: [ObjectIdentifier: FrameConnection] = [:]

    init(hello: SessionHello) {
        self.hello = hello
    }

    func serve(_ transport: any HostTransport) async {
        let connection = FrameConnection(transport: transport, role: .host)
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        await connection.start()
        Task {
            for await message in connection.rpcMessages {
                self.answer(message, on: connection)
            }
            self.forget(key)
        }
    }

    private func answer(_ message: [UInt8], on connection: FrameConnection) {
        guard case .request(let id, let method) = try? RPCEnvelope(json: message) else { return }
        let json: [UInt8]?
        if method == RPCMethod.sessionHello.name {
            json = try? RPCCoding.encode(RPCSuccess(id: id, result: hello))
        } else {
            let error = RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
            json = try? RPCCoding.encode(RPCFailure(id: id, error: error))
        }
        if let json { try? connection.sendRPC(json) }
    }

    private func forget(_ key: ObjectIdentifier) {
        connections[key] = nil
    }
}
