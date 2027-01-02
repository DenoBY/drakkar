import DrakkarModel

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

/// `drakkar-host proxy --stdio`: the channel ssh opens from the Mac, relayed to the daemon's socket.
///
/// No daemon of this build answers there: the proxy starts one, which takes over from a daemon of an older
/// build, and waits for its handshake. A newer build keeps the server: the proxy relays to its daemon, or becomes its
/// proxy when no daemon answers. The daemon outlives the proxy: a closed ssh channel ends only the proxy.
package enum Proxy {
    /// How long the proxy waits for the daemon it started to answer.
    static let startTimeout: Duration = .seconds(15)

    /// Relays stdin and stdout to the daemon until the daemon or the client hangs up.
    ///
    /// - Parameter build: The build of this binary.
    /// - Returns: 0 once the relay ends; 1 when stdin or stdout cannot carry it or no daemon could be started.
    package static func run(build: String) async -> Int32 {
        // A client gone mid-write must end the write with an error, not the process with a signal.
        signal(SIGPIPE, SIG_IGN)
        guard Relay.isStream(STDIN_FILENO), Relay.isStream(STDOUT_FILENO) else {
            POSIX.writeAll(
                STDERR_FILENO,
                Array("drakkar-host: stdin and stdout must be pipes, sockets or a terminal, not files.\n".utf8)
            )
            return 1
        }
        let folder: HostFolder
        do {
            folder = try HostFolder.ofCurrentUser()
        } catch {
            POSIX.writeAll(STDERR_FILENO, Array("drakkar-host: \(ErrorText.of(error))\n".utf8))
            return 1
        }
        let log = LinuxPlatform(logFile: try? folder.logFile(), process: "proxy").log
        let socket: String
        do {
            socket = OwnProcesses.daemonSocket(in: try folder.runFolder())
        } catch {
            log.error("proxy --stdio failed", error: error)
            return 1
        }
        guard await meetDaemon(on: socket, build: build, folder: folder, log: log) else { return 1 }
        let own: OwnProcesses
        let descriptor: Int32
        do {
            own = try folder.ownProcesses()
            try own.enroll()
            descriptor = try UnixSocket.dial(socket).descriptor
        } catch {
            log.error("proxy --stdio failed", error: error)
            return 1
        }
        defer { own.leave() }
        await Relay.run(socket: descriptor)
        return 0
    }

    private static func meetDaemon(
        on socket: String,
        build: String,
        folder: HostFolder,
        log: DrakkarLog
    ) async -> Bool {
        let running = await handshake(on: socket, build: build)
        if let running, running.build == build {
            // The client meets the unit's daemon, not the one that gives way to it and drops the connection.
            if await DaemonLauncher.moveUnderSystemd(daemon: running.pid, build: build, folder: folder, log: log),
                !(await waitForDaemon(socket, build: build, other: running.pid))
            {
                log.error("proxy --stdio: the systemd unit's daemon did not take over; going on with \(running.pid)")
            }
        } else if let running, DrakkarBuild.newest(of: [running.build], newerThan: build) != nil {
            log.notice("proxy --stdio: the daemon of the newer build \(running.build) keeps the work")
        } else if running == nil, let newer = newestInstalled(in: folder, newerThan: build) {
            log.notice("proxy --stdio: no daemon answers; the newer build \(newer.build) starts its own")
            do {
                try Spawn.become([newer.program, "proxy", "--stdio"], environment: ownEnvironment())
            } catch {
                log.error("proxy --stdio failed", error: error)
                return false
            }
        } else {
            guard let program = Spawn.ownProgram else {
                log.error("proxy --stdio: /proc/self/exe does not read")
                return false
            }
            await DaemonLauncher.start(program: program, build: build, folder: folder, log: log)
            guard await waitForDaemon(socket, build: build) else {
                log.error("proxy --stdio: no daemon of build \(build) answers")
                return false
            }
        }
        return true
    }

    private static func handshake(on socket: String, build: String) async -> (build: String, pid: Int32)? {
        guard let daemon = await LiveDaemon.reach(socket, build: build) else { return nil }
        await daemon.disconnect()
        return (daemon.handshake.build, daemon.peer.pid)
    }

    private static func newestInstalled(in folder: HostFolder, newerThan build: String) -> (
        build: String, program: String
    )? {
        let program = { (build: String) in folder.binFolder + "/" + build + "/drakkar-host" }
        let installed = POSIX.names(in: folder.binFolder).filter { access(program($0), X_OK) == 0 }
        return DrakkarBuild.newest(of: installed, newerThan: build).map { ($0, program($0)) }
    }

    private static func ownEnvironment() -> [String] {
        ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
    }

    /// Waits for a daemon of `build` to answer on `socket`, one other than the process `other` when given.
    private static func waitForDaemon(_ socket: String, build: String, other: Int32? = nil) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + startTimeout
        while clock.now < deadline {
            if let daemon = await handshake(on: socket, build: build), daemon.build == build, daemon.pid != other {
                return true
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}
