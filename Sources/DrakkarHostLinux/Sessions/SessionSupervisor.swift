import DrakkarProtocol
import Logging

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The daemon's sessions: met by their sockets in `sessions/`, so a daemon finds those an earlier one started,
/// and followed until each ends.
actor SessionSupervisor {
    /// A session the daemon met, and its connection, which ends when the session does.
    private struct Session {
        let hello: SessionHello
        let connection: FrameConnection
    }

    private let folder: String
    private let logger: Logger
    private var sessions: [SessionID: Session] = [:]
    private var ended: @Sendable () async -> Void = {}

    /// How long a session may take to answer the handshake.
    static let helloTimeout: Duration = .seconds(5)

    /// - Parameters:
    ///   - folder: The sessions' folder, `<run folder>/sessions`.
    ///   - logger: Where the sessions met and ended are told.
    init(folder: String, logger: Logger) {
        self.folder = folder
        self.logger = logger
    }

    /// Whether a session runs, as far as the daemon met it.
    var isEmpty: Bool { sessions.isEmpty }

    /// Calls `action` after each session ends.
    func onEnd(_ action: @escaping @Sendable () async -> Void) {
        ended = action
    }

    /// Meets the sessions whose sockets the daemon has not met yet, and removes the sockets nobody listens on: a
    /// session the machine's restart ended leaves its socket behind.
    func refresh() async {
        for name in POSIX.names(in: folder) where name.hasSuffix(".sock") {
            guard let id = SessionID(String(name.dropLast(".sock".count))), sessions[id] == nil else { continue }
            let path = folder + "/" + name
            let identity = FileIdentity(of: path)
            switch await Self.meet(path) {
            case .met(let hello, let connection):
                sessions[id] = Session(hello: hello, connection: connection)
                logger.info("Met session \(id) of build \(hello.build), process \(hello.pid).")
                Task {
                    _ = await connection.ended()
                    await self.forget(id)
                }
            case .absent:
                removeSocket(path, ifStill: identity)
            case .unanswered:
                logger.error("Session \(id) does not answer on its socket.")
            }
        }
    }

    private func forget(_ id: SessionID) async {
        guard sessions.removeValue(forKey: id) != nil else { return }
        logger.info("Session \(id) ended.")
        await ended()
    }

    private enum Meeting {
        case met(SessionHello, FrameConnection)
        case absent
        case unanswered
    }

    private static func meet(_ path: String) async -> Meeting {
        let transport: SocketTransport
        do throws(UnixSocketError) {
            transport = try await SocketTransport.connect(to: path).0
        } catch .absent {
            return .absent
        } catch {
            return .unanswered
        }
        let connection = FrameConnection(transport: transport, role: .client)
        await connection.start()
        let request = RPCRequest(
            id: RequestID(rawValue: 1),
            method: RPCMethod.sessionHello.name,
            params: SessionHelloParams(sessionProtocolVersion: SessionProtocol.version)
        )
        let timer = Task {
            try await Task.sleep(for: helloTimeout)
            await connection.close()
        }
        defer { timer.cancel() }
        guard let json = try? RPCCoding.encode(request), (try? connection.sendRPC(json)) != nil else {
            await connection.close()
            return .unanswered
        }
        var replies = connection.rpcMessages.makeAsyncIterator()
        guard let reply = await replies.next(),
            let answer = try? RPCCoding.decode(RPCSuccess<SessionHello>.self, from: reply)
        else {
            await connection.close()
            return .unanswered
        }
        return .met(answer.result, connection)
    }
}
