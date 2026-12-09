import Darwin

/// Ends the programs of a terminal as closing the terminal would: SIGHUP to the group of the program in front and to
/// the session around it, SIGKILL to them after a grace.
///
/// Holds no terminal: the SIGKILL comes even when the view that hung up is gone by then.
package enum ProcessHangUp {
    /// Sends SIGHUP now and SIGKILL after `grace`.
    ///
    /// Drakkar's own session and group are never signalled.
    ///
    /// - Parameters:
    ///   - pid: The program in front of the terminal.
    ///   - grace: How long the program may take to end after SIGHUP.
    /// - Returns: The task that sends SIGKILL; `nil` when there is nothing to signal.
    @discardableResult
    package static func hangUp(_ pid: pid_t, grace: Duration) -> Task<Void, Never>? {
        let session = getsid(pid)
        guard session > 0 else { return nil }
        let groups = Set([getpgid(pid), session]).filter { $0 > 1 && $0 != getsid(0) && $0 != getpgrp() }
        guard !groups.isEmpty else { return nil }
        for group in groups { killpg(group, SIGHUP) }
        return Task {
            try? await Task.sleep(for: grace)
            let stillTheSameProgram = getsid(pid) == session
            guard stillTheSameProgram else { return }
            for group in groups { killpg(group, SIGKILL) }
        }
    }
}
