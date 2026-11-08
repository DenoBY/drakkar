import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Logging

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// `drakkar-host daemon`: the host of a server, one for the user. It owns the engine, listens on
/// `daemon.sock` (0600) for proxies, keeps the hook endpoint and meets the sessions.
///
/// - It does not end on its own while it lives: no idle timeout. It ends on SIGTERM, `host.shutdown` with no
///   session running, or `host.handover` to a newer daemon; sessions are processes of their own and keep running.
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
        sessions = SessionSupervisor(folder: run + "/sessions", logger: logger)
    }

    /// How long the daemon waits for the one it took over from to end, before it looks at what still runs.
    static let previousEndWait: Duration = .seconds(10)

    /// Runs the daemon.
    ///
    /// - Parameters:
    ///   - build: The build of this binary.
    ///   - replace: Whether to take over from a daemon of this same build too.
    /// - Returns: 0 when a daemon of this build already runs; 1 when the daemon could not start. A daemon that
    ///   started ends its process itself.
    package static func run(build: String, replace: Bool) async -> Int32 {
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
        let lock: Int32
        do {
            run = try folder.runFolder()
            hostId = try folder.hostID()
            lock = try HostFolder.lock(run + "/daemon.lock")
        } catch {
            logger.error("daemon: \(error)")
            return 1
        }
        let daemon = HostDaemon(folder: folder, run: run, logger: logger)
        let previous = await LiveDaemon.reach(daemon.socketPath, build: build)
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
        let engine = HostEngine(
            identity: HostEngine.Identity(hostId: hostId, build: build),
            platform: platform,
            daemon: daemon
        )
        await daemon.settle(after: previous)
        POSIX.closeDescriptor(lock)
        Signals.handle([SIGTERM, SIGINT]) { _ in Task { await daemon.terminate() } }
        logger.info("The daemon of build \(build) serves.")
        for await transport in server.connections {
            await engine.accept(transport)
        }
        // The socket closed: the daemon gives way or stops, and ends its process once the caller has its answer.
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
            do {
                try await previous.handOver(to: build)
                logger.info("Took over from the daemon of build \(previous.handshake.build), process \(previous.peer.pid).")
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
    private func settle(after previous: LiveDaemon?) async {
        do {
            hooks = await HookListener.start(keptIn: try folder.subfolder("state") + "/hooks.json", logger: logger)
        } catch {
            logger.error("The hook endpoint cannot be kept: \(error)")
        }
        // The daemon given way to ends a moment after the handover: until then its version still runs.
        await previous?.ended(within: Self.previousEndWait)
        let folder = folder
        let logger = logger
        await sessions.onEnd { _ = VersionCleanup.run(in: folder, logger: logger) }
        await sessions.refresh()
        VersionCleanup.run(in: folder, logger: logger)
    }

    // MARK: - HostDaemonControl

    package func handOver(to build: String) async throws(HostError) {
        guard !stopping else { throw .refused(.stopping) }
        stopping = true
        logger.info("Handing over to the daemon of build \(build).")
        await letGo()
    }

    package func shutDown() async throws(HostError) {
        guard !stopping else { throw .refused(.stopping) }
        await sessions.refresh()
        guard await sessions.isEmpty else { throw .busy(.sessionsRunning) }
        stopping = true
        logger.info("Stopping on host.shutdown.")
        await letGo()
        removeSocket()
    }

    package func exit() async {
        endProcess(0)
    }

    /// Stops on SIGTERM: sessions keep running, the next daemon finds them.
    func terminate() async {
        if !stopping {
            stopping = true
            logger.info("Stopping on a signal.")
            await letGo()
            removeSocket()
        }
        endProcess(0)
    }

    /// Stops taking connections and lets the hook port go.
    private func letGo() async {
        await server?.close()
        await hooks?.close()
        hooks = nil
    }

    /// Removes the daemon's socket if it is still this daemon's, under the lock a starting daemon takes.
    private func removeSocket() {
        guard let lock = try? HostFolder.lock(lockPath) else { return }
        defer { POSIX.closeDescriptor(lock) }
        DrakkarHostLinux.removeSocket(socketPath, ifStill: socketIdentity)
    }
}

/// Ends the process: libc's `exit`, which `HostDaemonControl.exit()` hides inside the daemon.
private func endProcess(_ status: Int32) -> Never {
    exit(status)
}
