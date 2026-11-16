import DrakkarHost
import DrakkarModel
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

/// `drakkar-host daemon`: the host of a server, one for the user. It owns the engine, listens on
/// `daemon.sock` (0600) for proxies, keeps the hook endpoint and meets the sessions.
///
/// - It does not end on its own while it lives: no idle timeout. It ends on SIGTERM, `host.shutdown` with no
///   session running, or `host.handover` to a newer daemon; sessions are processes of their own and keep running. Only
///   `host.shutdown` with `endingSessions` ends them too, and leaves the host off at the machine's next start.
/// - A daemon that starts while another answers on the socket takes over from it when that one is of another
///   build, or with `--replace`; one of its own build is left alone.
/// - Starting takes `daemon.lock`, so two daemons starting at once take turns.
package actor HostDaemon: HostDaemonControl {
    private let folder: HostFolder
    private let socketPath: String
    private let lockPath: String
    private let logger: Logger
    private let sessions: SessionSupervisor
    private var server: UnixSocketServer?
    private var socketIdentity: FileIdentity?
    private var hooks: HookListener?
    private var stopping = false

    private init(folder: HostFolder, run: String, logger: Logger) {
        self.folder = folder
        socketPath = run + "/daemon.sock"
        lockPath = run + "/daemon.lock"
        self.logger = logger
        let files: String?
        do {
            files = try folder.sessionFilesFolder()
        } catch {
            logger.error("The sessions' files cannot be kept, a paste is refused: \(error)")
            files = nil
        }
        sessions = SessionSupervisor(folder: run + "/sessions", files: files, logger: logger)
    }

    /// How long the daemon waits for the one it took over from to end, before it looks at what still runs.
    static let previousEndWait: Duration = .seconds(10)
    /// How long a daemon that stops with its sessions waits for them after each signal it sends.
    static let sessionEndWait: Duration = .seconds(5)

    /// Runs the daemon.
    ///
    /// - Parameters:
    ///   - build: The build of this binary.
    ///   - replace: Whether to take over from a daemon of this same build too.
    ///   - makeEngine: Builds the engine the daemon serves, for the host of `hostId` on `platform`, which keeps
    ///     its data in `storage`.
    /// - Returns: 0 when a daemon of this build already runs; 1 when the daemon could not start. A daemon that
    ///   started ends its process itself.
    package static func run(
        build: String,
        replace: Bool,
        makeEngine:
            @Sendable (
                _ hostId: HostID, _ platform: LinuxPlatform, _ storage: HostStorage, _ daemon: any HostDaemonControl
            ) -> HostEngine
    ) async -> Int32 {
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        chdir("/")
        let folder: HostFolder
        do {
            folder = try HostFolder.ofCurrentUser()
        } catch {
            POSIX.writeAll(STDERR_FILENO, Array("drakkar-host: \(error)\n".utf8))
            return 1
        }
        let platform = LinuxPlatform(logFile: try? folder.logFile(), process: "daemon")
        let logger = platform.logger
        let run: String
        let hostId: HostID
        let state: String
        let lock: Int32
        do {
            run = try folder.runFolder()
            hostId = try await folder.hostID()
            state = try folder.subfolder("state")
            lock = try await HostFolder.lockWithoutBlocking(run + "/daemon.lock")
        } catch {
            logger.error("daemon: \(error)")
            return 1
        }
        let daemon = HostDaemon(folder: folder, run: run, logger: logger)
        let previous: LiveDaemon?
        switch await LiveDaemon.probe(daemon.socketPath, build: build) {
        case .none:
            previous = nil
        case .daemon(let live):
            previous = live
        case .silent(let peer):
            // A daemon that cannot give way by handover is stopped: left running, it would keep its sessions'
            // hooks port with no socket to reach it by.
            logger.error("The daemon on the socket, process \(peer.pid), does not answer; stopping it.")
            kill(peer.pid, SIGTERM)
            if await !LiveDaemon.ended(peer.pid, within: previousEndWait) {
                logger.error("The daemon, process \(peer.pid), did not end on SIGTERM; killing it.")
                kill(peer.pid, SIGKILL)
                await LiveDaemon.ended(peer.pid, within: previousEndWait)
            }
            previous = nil
        }
        if let previous, previous.handshake.build == build, !replace {
            logger.info("A daemon of this build already runs, process \(previous.peer.pid).")
            await previous.disconnect()
            POSIX.closeDescriptor(lock)
            return 0
        }
        guard let server = await daemon.listen(build: build, after: previous) else {
            POSIX.closeDescriptor(lock)
            return 1
        }
        let terminals = SessionTerminals(folder: folder, sessions: daemon.sessions, logger: logger)
        // The projects' preferences, backlogs and Review's notes, in the host's state shared by the home's machines.
        let storage = HostStorage.inFolder(URL(filePath: state, directoryHint: .isDirectory), log: platform.log)
        let engine = makeEngine(hostId, platform.with(terminals: terminals), storage, daemon)
        await daemon.settle(after: previous, engine: engine)
        POSIX.closeDescriptor(lock)
        Signals.handle([SIGTERM, SIGINT]) { _ in Task { await daemon.terminate() } }
        logger.info("The daemon of build \(build) serves.")
        for await transport in server.connections {
            await engine.accept(transport)
        }
        // The socket closed: the daemon gives way or stops, and ends its process once the caller has its answer.
        // The servers its gateway keeps for agents go first: a server need not end with its input.
        await engine.stopConnections()
        await daemon.serverClosed()
        while true {
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    /// Listens on a socket of its own, takes over from `previous`, then puts the socket in place of the
    /// daemon's: a proxy meets the old daemon or this one, and never no socket.
    ///
    /// - Returns: The server, `nil` when the daemon cannot start.
    private func listen(build: String, after previous: LiveDaemon?) async -> UnixSocketServer? {
        let draft = socketPath.dropLast("daemon.sock".count) + "daemon.\(getpid()).sock"
        let draftPath = String(draft)
        unlink(draftPath)
        let server: UnixSocketServer
        do {
            server = try await UnixSocketServer.listen(at: draftPath)
        } catch {
            logger.error("daemon: \(error)")
            return nil
        }
        if let previous {
            do throws(HostError) {
                try await previous.handOver(to: build)
                logger.info(
                    "Took over from the daemon of build \(previous.handshake.build), process \(previous.peer.pid)."
                )
            } catch .refused(.stopping) {
                // It stops on its own: it lets go of the same.
                await previous.ended(within: Self.previousEndWait)
            } catch {
                logger.error("The daemon of build \(previous.handshake.build) did not hand over: \(error)")
                await server.close()
                unlink(draftPath)
                return nil
            }
        }
        guard rename(draftPath, socketPath) == 0 else {
            logger.error("daemon: \(SystemError("rename", path: socketPath))")
            await server.close()
            unlink(draftPath)
            return nil
        }
        self.server = server
        socketIdentity = FileIdentity(of: socketPath)
        return server
    }

    /// Listens for hooks, meets the sessions and removes the versions nothing runs, before the daemon serves: a
    /// client that meets it meets it whole.
    private func settle(after previous: LiveDaemon?, engine: HostEngine) async {
        // `DRAKKAR_HOST_HOOK_TRACE` logs each request as the engine's order takes it, for the tests: which of two
        // requests was read whole first shows nowhere else, not in the socket's queues the listener already emptied.
        let traced = getenv("DRAKKAR_HOST_HOOK_TRACE") != nil
        let hookLogger = logger
        do {
            hooks = await HookListener.start(keptIn: try folder.machineStateFolder() + "/hooks.json", logger: logger) {
                let pending = engine.queueHook($0)
                if traced { hookLogger.info("hook queued: \($0.route) \($0.body.count) bytes") }
                return pending
            }
        } catch {
            logger.error("The hook endpoint cannot be kept: \(error)")
        }
        if let files = writeAgentSupport() { await engine.useAgentFiles(files) }
        // The flows' plugins name the hook port too: rebuilt for it before a client meets the daemon.
        if let hooks { await engine.useFlowHookURL(hooks.endpoint.hookURL) }
        // The daemon given way to ends a moment after the handover: until then its version still runs.
        await previous?.ended(within: Self.previousEndWait)
        let folder = folder
        let logger = logger
        await sessions.onEnd { _ = VersionCleanup.run(in: folder, logger: logger) }
        await sessions.refresh()
        VersionCleanup.mark(in: folder, logger: logger)
        VersionCleanup.run(in: folder, logger: logger)
        // Marks the versions in use again while the daemon lives, and removes those other machines let go.
        Task {
            while true {
                try? await Task.sleep(for: VersionCleanup.markInterval)
                VersionCleanup.mark(in: folder, logger: logger)
                VersionCleanup.run(in: folder, logger: logger)
            }
        }
    }

    // MARK: - HostDaemonControl

    package func handOver(to build: String) async throws(HostError) {
        guard !stopping else { throw .refused(.stopping) }
        stopping = true
        logger.info("Handing over to the daemon of build \(build).")
        await letGo()
    }

    package func shutDown(endingSessions: Bool) async throws(HostError) {
        guard !stopping else { throw .refused(.stopping) }
        if endingSessions {
            stopping = true
            logger.info("Stopping on host.shutdown with its sessions.")
            // No new client connects meanwhile; one connected already starts no session once they end (`isEnding`).
            await letGo()
            if await !sessions.endAll(waiting: Self.sessionEndWait) {
                logger.error("A session that does not answer its socket may still run.")
            }
            await DaemonLauncher.disableUnits(folder: folder, logger: logger)
            await removeSocket()
            return
        }
        await sessions.refresh()
        guard await sessions.isEmpty else { throw .busy(.sessionsRunning) }
        // A handover may have come in meanwhile.
        guard !stopping else { throw .refused(.stopping) }
        stopping = true
        logger.info("Stopping on host.shutdown.")
        await letGo()
        await removeSocket()
    }

    package func exit() async {
        endProcess(0)
    }

    /// Writes the files the agents start with for the hook endpoint now: the port is this machine's, so they are in
    /// its own folder, `machines/<key>/support/`.
    ///
    /// - Returns: What the agents the engine launches start with; `nil` when the hooks do not listen or the settings
    ///   file cannot be written, which is logged.
    private func writeAgentSupport() -> AgentLaunchFiles? {
        guard let hooks else { return nil }
        do {
            let support = try folder.machineSupportFolder()
            let written = try ClaudeAgentSupport.write(
                hookURL: hooks.endpoint.hookURL,
                in: URL(filePath: support, directoryHint: .isDirectory),
                user: ClaudeFolders(environment: ProcessInfo.processInfo.environment, home: folder.home)
            )
            // The agents start without these, the shells without status.
            for failure in written.leftOut {
                logger.error("Not written: \(failure.path): \(failure.reason)")
            }
            return AgentLaunchFiles(
                hookURL: hooks.endpoint.hookURL,
                token: hooks.endpoint.token,
                settings: written.settings,
                mcpConfig: written.mcpConfig,
                cleanSettings: written.cleanSettings
            )
        } catch {
            logger.error("The agents' settings file cannot be written: \(error)")
            return nil
        }
    }

    /// Stops on SIGTERM: sessions keep running, the next daemon finds them.
    func terminate() async {
        if !stopping {
            stopping = true
            logger.info("Stopping on a signal.")
            await letGo()
            await removeSocket()
        }
        endProcess(0)
    }

    /// Ends the process when the socket closed though the daemon neither gives way nor stops: a daemon nobody
    /// can reach must not keep the hook port. systemd starts it again; in the background, the next proxy does.
    func serverClosed() {
        guard !stopping else { return }
        logger.error("The daemon's socket closed; ending.")
        endProcess(1)
    }

    /// Stops taking connections and lets the hook port go.
    private func letGo() async {
        await server?.close()
        await hooks?.close()
        hooks = nil
    }

    /// Removes the daemon's socket if it is still this daemon's, under the lock a starting daemon takes.
    private func removeSocket() async {
        do {
            let lock = try await HostFolder.lockWithoutBlocking(lockPath)
            defer { POSIX.closeDescriptor(lock) }
            DrakkarHostLinux.removeSocket(socketPath, ifStill: socketIdentity)
        } catch {
            logger.error("The daemon's socket stays: \(error)")
        }
    }
}

/// Ends the process: libc's `exit`, which `HostDaemonControl.exit()` hides inside the daemon.
private func endProcess(_ status: Int32) -> Never {
    exit(status)
}
