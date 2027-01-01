import DrakkarModel

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// Starts a session in the background: under the user's systemd in a transient scope of its own, else as a
/// process of its own session.
///
/// The scope, `drakkar-session-<id>.scope`, keeps the session's agent out of the daemon's cgroup: the daemon's
/// unit stopping, a newer build's handover, or a memory limit or OOM kill of the daemon's do not reach it. Without
/// a user systemd to talk to (no bus, no login session, no lingering) the session only leaves the starter's
/// session (`setsid`), and the log says why.
package enum SessionLauncher {
    /// A session as it started: its process, and the scope its program runs in with it.
    struct Started: Sendable {
        /// The session's process, the starter's child.
        let process: pid_t
        /// Its systemd scope, `drakkar-session-<id>.scope`; `nil` for a session started without one.
        let scope: String?
    }

    /// Starts `drakkar-host session <id> … -- <program…>` of this binary and returns at once.
    ///
    /// - Parameters:
    ///   - command: The session's id, folder, size and program; its `detach` is not passed on.
    ///   - host: The `drakkar-host` that runs it.
    ///   - environment: The program's environment, `NAME=value`; `nil` for this process's.
    ///   - log: Where the way it starts, and why, is told.
    /// - Returns: The session's process and scope.
    /// - Throws: `SystemError` when no process could be started.
    @discardableResult
    static func start(
        _ command: SessionCommand,
        by host: String? = Spawn.ownProgram,
        environment: [String]? = nil,
        log: DrakkarLog
    ) async throws(SystemError) -> Started {
        guard let host else {
            throw SystemError("readlink", path: "/proc/self/exe", reason: "does not read")
        }
        var command = command
        command.detach = false
        let id = command.id
        let session = [host, "session"] + command.arguments
        let started: Started
        switch await userSystemd() {
        case .available(let systemdRun):
            let unit = "drakkar-session-\(id)"
            started = Started(
                process: try Spawn.start(
                    [systemdRun, "--user", "--scope", "--collect", "--unit=\(unit)", "--"] + session,
                    environment: environment
                ),
                scope: unit + ".scope"
            )
        case .unavailable(let reason):
            log.info("Session \(id) starts without a scope of its own: \(reason).")
            started = Started(process: try Spawn.start(session, environment: environment), scope: nil)
        }
        // The session is the starter's child to its end (systemd-run --scope becomes it): unreaped, it would stay
        // a zombie of the daemon's.
        Task { _ = await Spawn.exit(of: started.process) }
        return started
    }

    /// Stops a session that hangs: SIGTERM, then SIGKILL after `grace`, to its process and to every process of its
    /// scope, its program's included, which would run on without the session.
    ///
    /// - Parameters:
    ///   - session: The session as it started.
    ///   - systemctl: The `systemctl` that signals the scope; `nil` where there is none.
    ///   - grace: How long the session and its program have to end after SIGTERM.
    static func stop(
        _ session: Started,
        systemctl: String? = Executables.find("systemctl"),
        grace: Duration = .seconds(2)
    ) async {
        let deadline = ContinuousClock.now + grace
        let scope = session.scope.flatMap { scope in systemctl.map { (unit: scope, systemctl: $0) } }
        kill(session.process, SIGTERM)
        if let scope { await signal(scope.unit, "SIGTERM", systemctl: scope.systemctl) }
        if await !ProcessEnd.wait(for: session.process, upTo: grace) { kill(session.process, SIGKILL) }
        guard let scope else { return }
        try? await Task.sleep(until: deadline)
        await signal(scope.unit, "SIGKILL", systemctl: scope.systemctl)
    }

    /// Sends `signal` to every process of the user's systemd unit `unit`; one that is gone already takes none.
    private static func signal(_ unit: String, _ signal: String, systemctl: String) async {
        _ = try? await Spawn.run([systemctl, "--user", "kill", "--signal=\(signal)", unit])
    }

    /// `drakkar-host session <id> --detach … -- <program…>`: starts the session as the daemon does, and returns.
    ///
    /// - Returns: 0 once it is started, 1 when it could not be.
    package static func detach(_ command: SessionCommand) async -> Int32 {
        let logFile = (try? HostFolder.ofCurrentUser()).flatMap { try? $0.logFile() }
        let log = LinuxPlatform(logFile: logFile, process: "session").log
        do {
            try await start(command, log: log)
            return 0
        } catch {
            log.error("Session \(command.id) cannot be started", error: error)
            return 1
        }
    }

    enum UserSystemd {
        case available(systemdRun: String)
        case unavailable(String)
    }

    /// Whether the user's systemd answers, and its `systemd-run`.
    static func userSystemd() async -> UserSystemd {
        guard let systemdRun = Executables.find("systemd-run") else { return .unavailable("no systemd-run") }
        guard let systemctl = Executables.find("systemctl") else { return .unavailable("no systemctl") }
        let answers = (try? await Spawn.run([systemctl, "--user", "show-environment"])) == 0
        return answers ? .available(systemdRun: systemdRun) : .unavailable("the user's systemd does not answer")
    }
}
