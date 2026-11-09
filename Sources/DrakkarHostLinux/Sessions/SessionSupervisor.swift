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
        let link: SessionLink
    }

    private let folder: String
    /// The folder of what the sessions are given, a folder per session; `nil` when there is none.
    nonisolated let files: String?
    private let logger: Logger
    private var sessions: [SessionID: Session] = [:]
    private var ended: @Sendable () async -> Void = {}

    /// How long a session may take to answer the handshake.
    static let helloTimeout: Duration = .seconds(5)

    /// - Parameters:
    ///   - folder: The sessions' folder, `<run folder>/sessions`.
    ///   - files: The folder of what the sessions are given, a folder per session (`HostFolder.sessionFilesFolder`),
    ///     which goes when the session does; `nil` when there is none.
    ///   - logger: Where the sessions met and ended are told.
    init(folder: String, files: String?, logger: Logger) {
        self.folder = folder
        self.files = files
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
            case .met(let hello, let link):
                // Re-check after await: another refresh may have met the session meanwhile.
                guard sessions[id] == nil else {
                    await link.connection.close()
                    continue
                }
                sessions[id] = Session(hello: hello, link: link)
                logger.info("Met session \(id) of build \(hello.build), process \(hello.pid).")
                Task {
                    _ = await link.connection.ended()
                    await self.forget(id)
                }
            case .absent:
                removeSocket(path, ifStill: identity)
            case .unanswered:
                logger.error("Session \(id) does not answer on its socket.")
            }
        }
        removeFilesOfEndedSessions()
    }

    private func forget(_ id: SessionID) async {
        guard let session = sessions.removeValue(forKey: id) else { return }
        logger.info("Session \(id) ended.")
        removeFiles(of: id)
        // The session closes its connection a moment before its process ends, and until then its version runs.
        let clock = ContinuousClock()
        let deadline = clock.now + Self.exitWait
        while POSIX.isRunning(session.hello.pid), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        await ended()
    }

    /// How long the daemon waits for an ended session's process to go before it looks at what still runs.
    static let exitWait: Duration = .seconds(5)

    /// Removes the files of the sessions whose sockets are gone: they ended while no daemon ran.
    private func removeFilesOfEndedSessions() {
        guard let files else { return }
        for name in POSIX.names(in: files) {
            guard let id = SessionID(name), sessions[id] == nil, access(folder + "/" + name + ".sock", F_OK) != 0
            else { continue }
            removeFiles(of: id)
        }
    }

    private func removeFiles(of id: SessionID) {
        guard let files else { return }
        let path = files + "/" + id.rawValue
        if !POSIX.removeTree(path), errno != ENOENT {
            logger.error("The files of session \(id) cannot be removed: \(SystemError("rmdir", path: path))")
        }
    }

    /// The link to a session the daemon met, `nil` for one it did not.
    func link(_ id: SessionID) -> SessionLink? {
        sessions[id]?.link
    }

    /// The sessions the daemon met.
    var running: [TerminalSessionInfo] {
        sessions.map {
            TerminalSessionInfo(
                sessionId: TerminalSessionID(rawValue: $0.key.rawValue),
                startedAt: $0.value.hello.startedAt
            )
        }
        .sorted { $0.startedAt < $1.startedAt }
    }

    private enum Meeting {
        case met(SessionHello, SessionLink)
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
        // A local socket cannot drop silently: no heartbeat.
        let connection = FrameConnection(transport: transport, role: .client, configuration: .inMemory)
        await connection.start()
        let link = SessionLink(connection: connection)
        await link.start()
        let timer = Task {
            try await Task.sleep(for: helloTimeout)
            await connection.close()
        }
        defer { timer.cancel() }
        do {
            let hello = try await link.call(
                .sessionHello,
                SessionHelloParams(sessionProtocolVersion: SessionProtocol.version)
            )
            return .met(hello, link)
        } catch {
            await connection.close()
            return .unanswered
        }
    }
}
