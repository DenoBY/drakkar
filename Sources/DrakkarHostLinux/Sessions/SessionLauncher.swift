import Logging

/// Starts a session in the background: under the user's systemd in a transient scope of its own, else as a
/// process of its own session.
///
/// The scope, `drakkar-session-<id>.scope`, keeps the session's agent out of the daemon's cgroup: the daemon's
/// unit stopping, a newer build's handover, or a memory limit or OOM kill of the daemon's do not reach it. Without
/// a user systemd to talk to (no bus, no login session, no lingering) the session only leaves the starter's
/// session (`setsid`), and the log says why.
package enum SessionLauncher {
    /// Starts `drakkar-host session <id> -- <program…>` of this binary and returns at once.
    ///
    /// - Parameters:
    ///   - id: The session's id.
    ///   - program: The program the session runs, then its arguments.
    ///   - logger: Where the way it starts, and why, is told.
    /// - Throws: `SystemError` when no process could be started.
    package static func start(_ id: SessionID, program: [String], logger: Logger) async throws(SystemError) {
        guard let own = Spawn.ownProgram else {
            throw SystemError("readlink", path: "/proc/self/exe", reason: "does not read")
        }
        let session = [own, "session", id.rawValue, "--"] + program
        switch await userSystemd() {
        case .available(let systemdRun):
            _ = try Spawn.start(
                [systemdRun, "--user", "--scope", "--collect", "--unit=drakkar-session-\(id)", "--"] + session
            )
        case .unavailable(let reason):
            logger.info("Session \(id) starts without a scope of its own: \(reason).")
            _ = try Spawn.start(session)
        }
    }

    /// `drakkar-host session <id> --detach -- <program…>`: starts the session as the daemon does, and returns.
    ///
    /// - Returns: 0 once it is started, 1 when it could not be.
    package static func detach(_ id: SessionID, program: [String]) async -> Int32 {
        let logFile = (try? HostFolder.ofCurrentUser()).flatMap { try? $0.logFile() }
        let logger = LinuxPlatform(logFile: logFile, process: "session").logger
        do {
            try await start(id, program: program, logger: logger)
            return 0
        } catch {
            logger.error("Session \(id) cannot be started: \(error)")
            return 1
        }
    }

    private enum UserSystemd {
        case available(systemdRun: String)
        case unavailable(String)
    }

    private static func userSystemd() async -> UserSystemd {
        guard let systemdRun = Executables.find("systemd-run") else { return .unavailable("no systemd-run") }
        guard let systemctl = Executables.find("systemctl") else { return .unavailable("no systemctl") }
        let answers = (try? await Spawn.run([systemctl, "--user", "show-environment"])) == 0
        return answers ? .available(systemdRun: systemdRun) : .unavailable("the user's systemd does not answer")
    }
}
