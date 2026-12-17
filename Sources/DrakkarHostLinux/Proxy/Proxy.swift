import DrakkarModel

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// `drakkar-host proxy --stdio`: the channel ssh opens from the Mac, relayed to the daemon's socket.
///
/// No daemon of this build answers there: the proxy starts one, which takes over from a daemon of another
/// build, and waits for its handshake. The daemon outlives the proxy: a closed ssh channel ends only the proxy.
package enum Proxy {
    /// How long the proxy waits for the daemon it started to answer.
    static let startTimeout: Duration = .seconds(15)

    /// Relays stdin and stdout to the daemon until the daemon or the client hangs up.
    ///
    /// - Parameter build: The build of this binary.
    /// - Returns: 0 once the relay ends; 1 when stdin or stdout cannot carry it or no daemon of this build
    ///   could be started.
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
            socket = try folder.runFolder() + "/daemon.sock"
        } catch {
            log.error("proxy --stdio failed", error: error)
            return 1
        }
        if let daemon = await answering(socket, build: build) {
            // The client meets the unit's daemon, not the one that gives way to it and drops the connection.
            if await DaemonLauncher.moveUnderSystemd(daemon: daemon, build: build, folder: folder, log: log),
                !(await waitForDaemon(socket, build: build, other: daemon))
            {
                log.error("proxy --stdio: the systemd unit's daemon did not take over; going on with \(daemon)")
            }
        } else {
            guard let program = Spawn.ownProgram else {
                log.error("proxy --stdio: /proc/self/exe does not read")
                return 1
            }
            await DaemonLauncher.start(program: program, build: build, folder: folder, log: log)
            guard await waitForDaemon(socket, build: build) else {
                log.error("proxy --stdio: no daemon of build \(build) answers")
                return 1
            }
        }
        let descriptor: Int32
        do {
            descriptor = try UnixSocket.dial(socket).descriptor
        } catch {
            log.error("proxy --stdio failed", error: error)
            return 1
        }
        await Relay.run(socket: descriptor)
        return 0
    }

    /// The process of the daemon of `build` that answers on `socket`, `nil` when none does.
    private static func answering(_ socket: String, build: String) async -> Int32? {
        guard let daemon = await LiveDaemon.reach(socket, build: build) else { return nil }
        await daemon.disconnect()
        return daemon.handshake.build == build ? daemon.peer.pid : nil
    }

    /// Waits for a daemon of `build` to answer on `socket`, one other than the process `other` when given.
    private static func waitForDaemon(_ socket: String, build: String, other: Int32? = nil) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + startTimeout
        while clock.now < deadline {
            if let daemon = await answering(socket, build: build), daemon != other { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}
