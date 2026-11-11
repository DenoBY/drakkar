import Logging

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
    /// Starts `drakkar-host session <id> … -- <program…>` of this binary and returns at once.
    ///
    /// - Parameters:
    ///   - command: The session's id, folder, size and program; its `detach` is not passed on.
    ///   - environment: The program's environment, `NAME=value`; `nil` for this process's.
    ///   - logger: Where the way it starts, and why, is told.
    /// - Returns: The session's process, this one's child.
    /// - Throws: `SystemError` when no process could be started.
    @discardableResult
    package static func start(_ command: SessionCommand, environment: [String]? = nil, logger: Logger)
        async throws(SystemError) -> pid_t
    {
        guard let own = Spawn.ownProgram else {
            throw SystemError("readlink", path: "/proc/self/exe", reason: "does not read")
        }
        var command = command
        command.detach = false
        let id = command.id
        let session = [own, "session"] + command.arguments
        let started: pid_t
        switch await userSystemd() {
        case .available(let systemdRun):
            started = try Spawn.start(
                [systemdRun, "--user", "--scope", "--collect", "--unit=drakkar-session-\(id)", "--"] + session,
                environment: environment
            )
        case .unavailable(let reason):
            logger.info("Session \(id) starts without a scope of its own: \(reason).")
            started = try Spawn.start(session, environment: environment)
        }
        // The session is the starter's child to its end (systemd-run --scope becomes it): unreaped, it would stay
        // a zombie of the daemon's.
        Task { _ = await Spawn.exit(of: started) }
        return started
    }

    /// `drakkar-host session <id> --detach … -- <program…>`: starts the session as the daemon does, and returns.
    ///
    /// - Returns: 0 once it is started, 1 when it could not be.
    package static func detach(_ command: SessionCommand) async -> Int32 {
        let logFile = (try? HostFolder.ofCurrentUser()).flatMap { try? $0.logFile() }
        let logger = LinuxPlatform(logFile: logFile, process: "session").logger
        do {
            try await start(command, logger: logger)
            return 0
        } catch {
            logger.error("Session \(command.id) cannot be started: \(error)")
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
