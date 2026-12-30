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
    nonisolated var pastes: PastedFiles? {
        files.map { PastedFiles(folder: URL(filePath: $0, directoryHint: .isDirectory)) }
    }

    private let log: DrakkarLog
    private nonisolated let sources = Mutex<[SessionID: SessionTerminalSource]>([:])
    private var sessions: [SessionID: Session] = [:]
    /// The sessions whose sockets took the connection and did not answer the handshake in time: they run, slow or hung.
    private var unanswered: Set<SessionID> = []
    private var ended: @Sendable () async -> Void = {}
    private var tell: @Sendable (TerminalSessionNews) -> Void = { _ in }
    /// Who waits for the last session to end, by their wait.
    private var emptyWatchers: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// Set once the daemon ends every session to stop with them: no new one starts.
    private(set) var isEnding = false

    /// How long a session may take to answer the handshake.
    static let helloTimeout: Duration = .seconds(5)

    /// - Parameters:
    ///   - folder: The sessions' folder, `<run folder>/sessions`.
    ///   - files: The folder of what the sessions are given, a folder per session (`HostFolder.sessionFilesFolder`),
    ///     which goes when the session does; `nil` when there is none.
    ///   - log: Where the sessions met and ended are told.
    init(folder: String, files: String?, log: DrakkarLog) {
        self.folder = folder
        self.files = files
        self.log = log
    }

    nonisolated func source(of id: SessionID) -> SessionTerminalSource? { sources.withLock { $0[id] } }

    /// Whether no session runs, as far as the daemon knows: one that did not answer in time runs too.
    var isEmpty: Bool { sessions.isEmpty && unanswered.isEmpty }

    /// Calls `action` after each session ends.
    func onEnd(_ action: @escaping @Sendable () async -> Void) {
        ended = action
    }

    func onNews(_ action: @escaping @Sendable (TerminalSessionNews) -> Void) {
        tell = action
    }

    /// Meets the sessions whose sockets the daemon has not met yet, and removes the sockets nobody listens on: a
    /// session the machine's restart ended leaves its socket behind.
    func refresh() async {
        let sockets = POSIX.names(in: folder).filter { $0.hasSuffix(".sock") }
        // A session that ended took its socket along.
        unanswered.formIntersection(sockets.compactMap { SessionID(String($0.dropLast(".sock".count))) })
        for name in sockets {
            guard let id = SessionID(String(name.dropLast(".sock".count))), sessions[id] == nil else { continue }
            let path = folder + "/" + name
            let identity = FileIdentity(of: path)
            let meeting = await Self.meet(path)
            unanswered.remove(id)
            switch meeting {
            case .met(let hello, let link):
                // Re-check after await: another refresh may have met the session meanwhile.
                guard sessions[id] == nil else {
                    await link.connection.close()
                    continue
                }
                sessions[id] = Session(hello: hello, link: link)
                log.info("Met session \(id) of build \(hello.build), process \(hello.pid).")
                let terminal = TerminalSessionID(rawValue: id.rawValue)
                if hello.servesCopies == true {
                    sources.withLock { $0[id] = SessionTerminalSource(of: terminal, link: link) }
                }
                if let agent = try? hello.agent?.decode(TerminalAgent.self) {
                    tell(.leftByLastRun(terminal, agent))
                }
                Task {
                    _ = await link.connection.ended()
                    await self.forget(id)
                }
            case .absent:
                removeSocket(path, ifStill: identity)
            case .unanswered:
                unanswered.insert(id)
                log.error("Session \(id) does not answer on its socket.")
            }
        }
        removeFilesOfEndedSessions()
    }

    private func forget(_ id: SessionID) async {
        guard let session = sessions.removeValue(forKey: id) else { return }
        log.info("Session \(id) ended.")
        sources.withLock { $0.removeValue(forKey: id) }?.finish()
        tell(.ended(TerminalSessionID(rawValue: id.rawValue)))
        if isEmpty {
            for watcher in emptyWatchers.values { watcher.yield() }
        }
        removeFiles(of: id)
        // The session closes its connection a moment before its process ends, and until then its version runs; it
        // is leaving, so the wait has no limit.
        await ProcessEnd.wait(for: session.hello.pid)
        await ended()
    }

    /// Removes the files of the sessions whose sockets are gone: they ended while no daemon ran.
    private func removeFilesOfEndedSessions() {
        guard let files else { return }
        for name in POSIX.names(in: files) {
            guard let id = SessionID(name), sessions[id] == nil, access(folder + "/" + name + ".sock", F_OK) != 0
            else { continue }
            removeFiles(of: id)
        }
        pastes?.removeUnreadFirst()
    }

    private func removeFiles(of id: SessionID) {
        guard let files else { return }
        let path = files + "/" + id.rawValue
        if !POSIX.removeTree(path), errno != ENOENT {
            log.error("The files of session \(id) cannot be removed", error: SystemError("rmdir", path: path))
        }
    }

    /// Ends every session the daemon meets, for a daemon that stops with them.
    ///
    /// SIGHUP goes to each program's group, as a pane closed; what still runs after `wait` gets SIGKILL to its group,
    /// and a session still there after that, SIGKILL to its own process. A session that does not answer a signal
    /// within `wait` is not waited for.
    ///
    /// - Returns: Whether none is left; one that never answered its socket is not known to end.
    func endAll(waiting wait: Duration) async -> Bool {
        isEnding = true
        await refresh()
        for signal in [TerminalSignal.hangup, .kill] {
            if isEmpty { return true }
            let links = sessions.map { (id: $0.key, link: $0.value.link) }
            await withDiscardingTaskGroup { group in
                for (id, link) in links {
                    let params = TerminalSignalParams(
                        sessionId: TerminalSessionID(rawValue: id.rawValue),
                        signal: signal
                    )
                    group.addTask {
                        _ = await TimeLimit.run(within: wait) { _ = try? await link.call(.terminalSignal, params) }
                    }
                }
            }
            if await waitUntilEmpty(within: wait) { return true }
        }
        for session in sessions.values {
            log.error("Session \(session.hello.id) did not end; killing its process \(session.hello.pid).")
            kill(session.hello.pid, SIGKILL)
        }
        return await waitUntilEmpty(within: wait)
    }

    /// Waits until no session runs, up to `limit`.
    ///
    /// - Returns: Whether none runs.
    private func waitUntilEmpty(within limit: Duration) async -> Bool {
        guard !isEmpty else { return true }
        let (ends, watcher) = AsyncStream.makeStream(of: Void.self)
        let id = UUID()
        emptyWatchers[id] = watcher
        let timer = Task {
            try? await Task.sleep(for: limit)
            watcher.finish()
        }
        for await _ in ends { break }
        timer.cancel()
        emptyWatchers[id] = nil
        return isEmpty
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
                SessionHelloParams(sessionProtocolVersion: SessionProtocol.version, holdsLastScreen: true)
            )
            return .met(hello, link)
        } catch {
            await connection.close()
            return .unanswered
        }
    }
}
