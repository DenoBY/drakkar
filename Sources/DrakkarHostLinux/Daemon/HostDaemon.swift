import DrakkarHost
import DrakkarModel
import DrakkarProtocol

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
/// - Every end goes one way (``end(status:)``): the process ends only once the engine stopped, so the servers of its
///   gateway, its children, end before it.
package actor HostDaemon: HostDaemonControl {
    private let folder: HostFolder
    private let socketPath: String
    private let run: String
    private let lockPath: String
    private let own: OwnProcesses
    private let log: DrakkarLog
    private let sessions: SessionSupervisor
    private let pastes: PastedFiles?
    private var server: UnixSocketServer?
    private var socketIdentity: FileIdentity?
    private var hooks: HookListener?
    private var stopping = false
    /// Whether a newer daemon took over: the socket is its own.
    private var handedOver = false
    /// The engine the daemon serves, and what its composition root stops before it.
    private var served: DaemonEngine?
    /// Marks the versions in use while the daemon lives.
    private var versionMarks: Task<Void, Never>?
    /// The end under way, once one came.
    private var ending: Task<Void, Never>?
    private let endProcess: @Sendable (Int32) async -> Void

    /// Makes the daemon of `folder`, its sockets in `run`; `endProcess` ends the process with its status: libc's
    /// `exit`, or a test's record of it.
    init(
        folder: HostFolder,
        run: String,
        own: OwnProcesses,
        log: DrakkarLog,
        endProcess: @escaping @Sendable (Int32) async -> Void
    ) {
        self.folder = folder
        self.run = run
        self.own = own
        socketPath = OwnProcesses.daemonSocket(in: run)
        lockPath = run + "/daemon.lock"
        self.log = log
        self.endProcess = endProcess
        do {
            pastes = PastedFiles(folder: URL(filePath: try folder.givenFilesFolder(), directoryHint: .isDirectory))
        } catch {
            log.error("Files for agents cannot be kept, a paste is refused", error: error)
            pastes = nil
        }
        sessions = SessionSupervisor(folder: run + "/sessions", oldFiles: folder.oldSessionFilesFolder, log: log)
    }

    /// How long the daemon waits for the one it took over from to end, before it looks at what still runs.
    static let previousEndWait: Duration = .seconds(10)
    /// How long the end of the daemon given way to may take: it waits for the caller to hang up, then stops the
    /// services of its end and of its engine one after another, each within its own limit.
    static let previousStopLimit: Duration = .seconds(90)
    /// How long a daemon that stops with its sessions waits for them after each signal it sends.
    static let sessionEndWait: Duration = .seconds(5)

    /// Runs the daemon.
    ///
    /// - Parameters:
    ///   - build: The build of this binary.
    ///   - replace: Whether to take over from a daemon of this same build too.
    ///   - makeEngine: Builds the engine the daemon serves, for the host of `hostId` on `platform`, which keeps
    ///     its data in `storage`, with what stops before it when the daemon ends.
    /// - Returns: 0 when a daemon of this build or a newer one already runs; 1 when the daemon could not start. A
    ///   daemon that started ends its process itself.
    package static func run(
        build: String,
        replace: Bool,
        makeEngine:
            @Sendable (
                _ hostId: HostID, _ platform: LinuxPlatform, _ storage: HostStorage, _ daemon: any HostDaemonControl
            ) -> DaemonEngine
    ) async -> Int32 {
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        chdir("/")
        let folder: HostFolder
        do {
            folder = try HostFolder.ofCurrentUser()
        } catch {
            POSIX.writeAll(STDERR_FILENO, Array("drakkar-host: \(ErrorText.of(error))\n".utf8))
            return 1
        }
        let platform = LinuxPlatform(logFile: try? folder.logFile(), process: "daemon")
        let log = platform.log
        let run: String
        let own: OwnProcesses
        let hostId: HostID
        let state: String
        let lock: Int32
        do {
            run = try folder.runFolder()
            own = try folder.ownProcesses()
            try own.enroll()
            hostId = try await folder.hostID()
            state = try folder.subfolder("state")
            lock = try await HostFolder.lockWithoutBlocking(run + "/daemon.lock")
        } catch {
            log.error("The daemon failed", error: error)
            return 1
        }
        let daemon = HostDaemon(folder: folder, run: run, own: own, log: log) {
            own.leave()
            exitProcess($0)
        }
        let previous: LiveDaemon?
        switch await LiveDaemon.probe(daemon.socketPath, build: build) {
        case .none:
            previous = nil
        case .daemon(let live):
            previous = live
        case .silent(let peer):
            // A daemon that cannot give way by handover is stopped: left running, it would keep its sessions'
            // hooks port with no socket to reach it by.
            log.error("The daemon on the socket, process \(peer.pid), does not answer; stopping it.")
            kill(peer.pid, SIGTERM)
            if await !LiveDaemon.ended(peer.pid, within: previousEndWait) {
                log.error("The daemon, process \(peer.pid), did not end on SIGTERM; killing it and its work.")
                // Read before the kill: its work is its descendants only while it lives.
                let leftovers = DaemonLeftovers.of(peer.pid)
                kill(peer.pid, SIGKILL)
                await LiveDaemon.ended(peer.pid, within: previousEndWait)
                await leftovers.end()
            }
            previous = nil
        }
        if let previous, previous.keepsWork(from: build, replace: replace) {
            log.notice(
                "The daemon of build \(previous.handshake.build) already runs, process \(previous.peer.pid)."
            )
            await previous.disconnect()
            POSIX.closeDescriptor(lock)
            return 0
        }
        guard let server = await daemon.listen(build: build, after: previous) else {
            POSIX.closeDescriptor(lock)
            return 1
        }
        let terminals = SessionTerminals(folder: folder, sessions: daemon.sessions, pastes: daemon.pastes, log: log)
        // The projects' preferences, backlogs and Review's notes, in the host's state shared by the home's machines.
        let storage = HostStorage.inFolder(URL(filePath: state, directoryHint: .isDirectory), log: platform.log)
        let served = makeEngine(hostId, platform.with(terminals: terminals), storage, daemon)
        let engine = served.engine
        await daemon.serve(served)
        await daemon.settle(after: previous, engine: engine)
        POSIX.closeDescriptor(lock)
        Signals.handle([SIGTERM, SIGINT]) { _ in Task { await daemon.terminate() } }
        log.notice("The daemon of build \(build) serves.")
        for await transport in server.connections {
            await engine.accept(transport, from: transport.isKnown ? .socket : .stranger(pid: transport.peer))
        }
        // The socket closed: the daemon gives way or stops, and ends its process once the caller has its answer.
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
        let draftPath = OwnProcesses.draftSocket(of: getpid(), in: run)
        unlink(draftPath)
        let server: UnixSocketServer
        do {
            server = try await UnixSocketServer.listen(at: draftPath, knowing: own.includes)
        } catch {
            log.error("The daemon failed", error: error)
            return nil
        }
        if let previous {
            do throws(HostError) {
                try await previous.handOver(to: build)
                log.notice(
                    "Took over from the daemon of build \(previous.handshake.build), process \(previous.peer.pid)."
                )
            } catch .refused(.stopping) {
                // It stops on its own: it lets go of the same.
                await previous.ended(within: Self.previousEndWait)
            } catch {
                log.error("The daemon of build \(previous.handshake.build) did not hand over", error: error)
                await server.close()
                unlink(draftPath)
                return nil
            }
        }
        guard rename(draftPath, socketPath) == 0 else {
            log.error("The daemon failed", error: SystemError("rename", path: socketPath))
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
        let hookLog = log
        do {
            hooks = await HookListener.start(
                keptIn: try folder.machineStateFolder() + "/hooks.json",
                log: log,
                routes: engine.hookRoutes,
                agents: engine.hookAgents
            ) {
                let pending = engine.queueHook($0)
                if traced { hookLog.info("hook queued: \($0.route) \($0.body.count) bytes") }
                return pending
            }
        } catch {
            log.error("The hook endpoint cannot be kept", error: error)
        }
        for agent in engine.adapters.all where agent.setup != nil {
            guard let write = agentSupportWriter(for: agent) else { continue }
            do throws(AgentFileFailure) {
                try await engine.useAgentFiles(for: agent.kind, writing: write)
            } catch {
                log.error("The agents' settings file cannot be written", error: error)
            }
        }
        // The daemon given way to ends a moment after the handover: until then its version still runs.
        let previousEnded = await previous?.ended(within: Self.previousEndWait) ?? true
        let folder = folder
        let log = log
        await sessions.onEnd { _ = VersionCleanup.run(in: folder, log: log) }
        await sessions.onNews { engine.queueTerminalNews($0) }
        await sessions.refresh()
        await engine.waitForQueued()
        VersionCleanup.mark(in: folder, log: log)
        VersionCleanup.run(in: folder, log: log)
        // Marks the versions in use again while the daemon lives, and removes those other machines let go.
        versionMarks = Task {
            // One whose engine stops longer than the wait keeps its version until it ended.
            if !previousEnded, let previous, await previous.ended(within: Self.previousStopLimit) {
                VersionCleanup.run(in: folder, log: log)
            }
            while (try? await Task.sleep(for: VersionCleanup.markInterval)) != nil {
                VersionCleanup.mark(in: folder, log: log)
                VersionCleanup.run(in: folder, log: log)
            }
        }
    }

    /// Takes the engine the daemon serves, before it serves.
    func serve(_ served: DaemonEngine) {
        self.served = served
    }

    // MARK: - HostDaemonControl

    package func isTakingOver(_ pid: Int32) -> Bool { own.isTakingOver(pid) }

    package func handOver(to build: String) async throws(HostError) {
        guard !stopping else { throw .refused(.stopping) }
        stopping = true
        handedOver = true
        log.notice("Handing over to the daemon of build \(build).")
        await letGo()
    }

    package func shutDown(endingSessions: Bool) async throws(HostError) {
        guard !stopping else { throw .refused(.stopping) }
        if endingSessions {
            stopping = true
            log.notice("Stopping on host.shutdown with its sessions.")
            // No new client connects meanwhile; one connected already starts no session once they end (`isEnding`).
            await letGo()
            if await !sessions.endAll(waiting: Self.sessionEndWait) {
                log.error("A session that does not answer its socket may still run.")
            }
            await DaemonLauncher.disableUnits(folder: folder, log: log)
            await removeSocket()
            return
        }
        await sessions.refresh()
        guard await sessions.isEmpty else { throw .busy(.sessionsRunning) }
        // A handover may have come in meanwhile.
        guard !stopping else { throw .refused(.stopping) }
        stopping = true
        log.notice("Stopping on host.shutdown.")
        await letGo()
        await removeSocket()
    }

    package func exit() async {
        await end(status: 0)
    }

    /// Makes the writer of the files the sessions of `agent` start with, for the hook endpoint now.
    ///
    /// The files carry the proxy the client gave in their settings; the port is this machine's, so they are in its own
    /// folder, `machines/<key>/support/`.
    ///
    /// - Returns: The writer; `nil` when the hooks do not listen or there is no support folder, which is logged.
    private func agentSupportWriter(for agent: any HostAgentAdapter) -> AgentFilesWriter? {
        guard let hooks else { return nil }
        let support: URL
        do {
            support = URL(filePath: try folder.machineSupportFolder(), directoryHint: .isDirectory)
        } catch {
            log.error("The agents' settings file cannot be written", error: error)
            return nil
        }
        let endpoint = hooks.endpoint
        let folders = ServerAgentFolders(
            support: support,
            home: folder.home,
            environment: ProcessInfo.processInfo.environment
        )
        let log = log
        return { env throws(AgentFileFailure) in
            let written = try agent.writeServerFiles(
                hookURL: endpoint.hookURL,
                token: endpoint.token,
                in: folders,
                env: env
            )
            // The agents start without these, the shells without status.
            for failure in written.leftOut {
                log.error("Not written: \(failure.reason)", detail: failure.path)
            }
            return written.files
        }
    }

    /// Stops on SIGTERM: sessions keep running, the next daemon finds them.
    func terminate() async {
        if !stopping {
            stopping = true
            log.notice("Stopping on a signal.")
        }
        await end(status: 0)
    }

    /// Ends the process when the socket closed though the daemon neither gives way nor stops: a daemon nobody
    /// can reach must not keep the hook port. systemd starts it again; in the background, the next proxy does.
    func serverClosed() async {
        guard !stopping else { return }
        stopping = true
        log.error("The daemon's socket closed; ending.")
        await end(status: 1)
    }

    /// Ends the daemon, once, in the order of ``endServices()``, and then its process with `status`; a second caller
    /// waits for the same end.
    private func end(status: Int32) async {
        if let ending { return await ending.value }
        let services = endServices()
        let endProcess = endProcess
        let ending = Task {
            await services.stop()
            await endProcess(status)
        }
        self.ending = ending
        await ending.value
    }

    /// What the daemon's end stops, in order: what clients and agents reach it by, what its composition root gave,
    /// the engine, and last its socket.
    private func endServices() -> ServiceGroup {
        let stop = ServiceGroup.Wait.ownWork
        let engine = served?.engine
        return ServiceGroup(
            [
                ServiceGroup.Entry("the socket and the hook port", waits: stop) { await self.letGo() },
                ServiceGroup.Entry("the versions' marks", waits: stop) { await self.stopMarkingVersions() },
            ]
                + (served?.stops ?? [])
                + [
                    // Each step of its own has its limit; a write of the user's data waits to its end.
                    ServiceGroup.Entry("the engine", waits: .toEnd) { await engine?.stop() },
                    ServiceGroup.Entry("the daemon's socket", waits: stop) { await self.removeOwnSocket() },
                ],
            log: log
        )
    }

    /// Stops taking connections and lets the hook port go.
    private func letGo() async {
        await server?.close()
        server = nil
        await hooks?.close()
        hooks = nil
    }

    private func stopMarkingVersions() async {
        versionMarks?.cancel()
        await versionMarks?.value
    }

    /// Removes the daemon's socket unless a newer daemon took over: that one holds the socket and, while it starts,
    /// the lock.
    private func removeOwnSocket() async {
        guard !handedOver else { return }
        await removeSocket()
    }

    /// Removes the daemon's socket if it is still this daemon's, under the lock a starting daemon takes.
    private func removeSocket() async {
        do {
            let lock = try await HostFolder.lockWithoutBlocking(lockPath)
            defer { POSIX.closeDescriptor(lock) }
            DrakkarHostLinux.removeSocket(socketPath, ifStill: socketIdentity)
        } catch {
            log.error("The daemon's socket stays", error: error)
        }
    }
}

/// The engine a daemon serves, with what its composition root stops when the daemon ends, before the engine: the
/// scheduler of automations, say.
package struct DaemonEngine: Sendable {
    package let engine: HostEngine
    package let stops: [ServiceGroup.Entry]

    package init(_ engine: HostEngine, stops: [ServiceGroup.Entry] = []) {
        self.engine = engine
        self.stops = stops
    }
}

/// Ends the process: libc's `exit`, which `HostDaemonControl.exit()` hides inside the daemon.
private func exitProcess(_ status: Int32) -> Never {
    exit(status)
}
