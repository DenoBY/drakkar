import Darwin
import Foundation

/// Finds and stops processes that outlived whoever started them, such as a command an agent left running in
/// the background of a workspace that is being deleted.
///
/// Such a process is told by a variable its starter put in the environment, such as `DRAKKAR_TOKEN`. macOS
/// shows no environment of Apple's own programs (`/usr/bin/tail`, `/bin/sleep`), so one of those counts when
/// a process of its process group carries the variable: the shell that started a pipeline gave it its group,
/// as `tail -f log | grep FAIL &` run by Claude Code, whose `grep` is its own `ugrep`.
package protocol LeftBehindProcesses: Sendable {
    /// Returns those of `pids` that are the user's and carry `variable` with one of `values`, themselves or
    /// through their process group.
    ///
    /// - Parameters:
    ///   - pids: The processes to look at.
    ///   - variable: The variable that marks them, such as `DRAKKAR_TOKEN`.
    ///   - values: The values it may have.
    /// - Returns: The marked processes.
    func marked(among pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) -> Set<Int32>

    /// Stops those of `pids` that are still marked as ``marked(among:carrying:oneOf:)`` finds them, and
    /// returns once they are gone or the wait is over.
    ///
    /// One no longer marked is a reused pid and is left alone. Each gets SIGTERM and SIGHUP, and SIGKILL
    /// when it is still there after a grace period; its whole process group does when every process of the
    /// group is one of those stopped.
    ///
    /// - Parameters:
    ///   - pids: The processes to stop.
    ///   - variable: The variable that marks them.
    ///   - values: The values it may have.
    /// - Returns: The marked processes still running.
    func stop(_ pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async -> Set<Int32>
}

/// ``LeftBehindProcesses`` with libproc and signals, reading the environment through ``ProcessCommandLines``.
package struct SystemLeftBehindProcesses: LeftBehindProcesses {
    private let commandLines: any ProcessCommandLines
    private let grace: Duration
    private let ownGroup: pid_t

    /// Creates the finder.
    ///
    /// - Parameters:
    ///   - commandLines: Where the environment of a process is read.
    ///   - grace: How long a process may take to end after SIGTERM before it gets SIGKILL.
    package init(commandLines: any ProcessCommandLines = SystemProcessCommandLines(), grace: Duration = .seconds(3)) {
        self.commandLines = commandLines
        self.grace = grace
        ownGroup = getpgrp()
    }

    package func marked(among pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) -> Set<Int32> {
        guard !values.isEmpty else { return [] }
        let uid = getuid()
        func carries(_ pid: Int32) -> Bool {
            guard Self.owner(of: pid) == uid, let value = commandLines.environmentValue(variable, of: pid) else {
                return false
            }
            return values.contains(value)
        }
        var groups: [pid_t: Bool] = [:]
        return pids.filter { pid in
            guard pid > 1, Self.owner(of: pid) == uid else { return false }
            if carries(pid) { return true }
            let group = getpgid(pid)
            // Drakkar's own group holds what it runs itself, which carries no token of its agents.
            guard group > 1, group != ownGroup else { return false }
            if let known = groups[group] { return known }
            let marked = Self.members(of: group).contains { $0 != pid && carries($0) }
            groups[group] = marked
            return marked
        }
    }

    package func stop(_ pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async -> Set<Int32> {
        let marked = marked(among: pids, carrying: variable, oneOf: values)
        guard !marked.isEmpty else { return [] }
        signal(marked, SIGTERM)
        signal(marked, SIGHUP)
        if await gone(marked, within: grace) { return [] }
        signal(marked.filter(Self.isAlive), SIGKILL)
        _ = await gone(marked, within: .seconds(2))
        return marked.filter(Self.isAlive)
    }

    /// Sends `signal` to each group made only of `pids`, and to each other pid by itself.
    private func signal(_ pids: Set<Int32>, _ signal: Int32) {
        var groups: Set<pid_t> = []
        var singles: Set<Int32> = []
        for pid in pids {
            let group = getpgid(pid)
            // Drakkar's own group, or one shared with a process not stopped, such as the claude that
            // started the command, gets no signal: only the process does.
            if group > 1, group != ownGroup, Self.members(of: group).isSubset(of: pids) {
                groups.insert(group)
            } else {
                singles.insert(pid)
            }
        }
        for group in groups { killpg(group, signal) }
        for pid in singles { kill(pid, signal) }
    }

    /// Waits until none of `pids` runs; true when they all went within `limit`.
    private func gone(_ pids: Set<Int32>, within limit: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while pids.contains(where: Self.isAlive) {
            guard clock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    private static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// The user id of the process, `nil` when it is gone.
    private static func owner(of pid: Int32) -> uid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbsi_uid
    }

    /// The processes of the process group `group`.
    private static func members(of group: pid_t) -> Set<Int32> {
        let type = UInt32(PROC_PGRP_ONLY)
        let estimate = proc_listpids(type, UInt32(group), nil, 0)
        guard estimate > 0 else { return [] }
        // Room for processes that join between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(estimate) / MemoryLayout<pid_t>.size + 16)
        let bytes = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(type, UInt32(group), buffer.baseAddress, Int32(buffer.count))
        }
        let count = max(0, Int(bytes) / MemoryLayout<pid_t>.size)
        return Set(pids.prefix(count).filter { $0 > 0 })
    }
}
