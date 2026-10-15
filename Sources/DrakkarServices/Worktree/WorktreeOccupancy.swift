import Darwin
import DrakkarCore
import Foundation
import os

/// Finds what keeps worktrees busy: processes inside them and the locks on them.
package protocol WorktreeOccupancy: Sendable {
    /// Returns what keeps each worktree busy.
    ///
    /// A process inside a nested worktree counts for every worktree that contains it. Drakkar's own
    /// tabs (`BusyReason.drakkarTab`) are not found here: the app state knows them.
    ///
    /// - Parameter worktrees: The worktrees to check, with their locks.
    /// - Returns: The reasons keyed by `worktree.path` as given; every worktree has an entry, empty when idle.
    func busyReasons(of worktrees: [ClassifiedWorktree]) async -> [URL: [BusyReason]]
}

/// `WorktreeOccupancy` on libproc and `ps`.
package struct SystemWorktreeOccupancy: WorktreeOccupancy {
    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    private let runner: any ProcessRunner
    private let isAlive: @Sendable (Int32) -> Bool
    private let ownPID: Int32

    /// Creates the occupancy check.
    ///
    /// - Parameters:
    ///   - runner: Runner for `ps`, which tells a reused pid from the process that took a lock.
    ///   - isAlive: Whether a process with the pid exists.
    ///   - ownPID: Drakkar's own pid, never reported: its working directory is not the user's work.
    package init(
        runner: any ProcessRunner,
        isAlive: @escaping @Sendable (Int32) -> Bool = ClaudeSessionStore.isProcessAlive,
        ownPID: Int32 = getpid()
    ) {
        self.runner = runner
        self.isAlive = isAlive
        self.ownPID = ownPID
    }

    package func busyReasons(of worktrees: [ClassifiedWorktree]) async -> [URL: [BusyReason]] {
        let processes = Self.processesWithWorkingDirectory().filter { $0.pid != ownPID }
        var lockAlive: [ClaudeLockKey: Bool] = [:]
        var reasons: [URL: [BusyReason]] = [:]
        for entry in worktrees {
            let folder = ClaudeHome.realPath(of: entry.worktree.path)
            var found: [BusyReason] =
                processes
                .filter { $0.directory == folder || $0.directory.hasPrefix(folder + "/") }
                .map { .process(pid: $0.pid, name: $0.name) }
            switch entry.lock {
            case .claude(_, _, let pid, let start):
                let key = ClaudeLockKey(pid: pid, start: start)
                if let known = lockAlive[key] {
                    found.append(.claudeLock(alive: known))
                } else {
                    let alive = await isClaudeLockAlive(pid: pid, start: start)
                    lockAlive[key] = alive
                    found.append(.claudeLock(alive: alive))
                }
            case .other(let reason):
                found.append(.foreignLock(reason: reason))
            case .drakkar, nil:
                // Drakkar does not lock its own workspaces; a lock it took is no one else's work.
                break
            }
            reasons[entry.worktree.path] = found
        }
        return reasons
    }

    /// Returns whether the Claude Code process that took a lock still runs.
    ///
    /// - Parameters:
    ///   - pid: The pid written in the lock.
    ///   - start: The lock's `ps -o lstart=` time in UTC; when given, a process with the same pid that
    ///     started at another time is a reused pid, not the lock's holder.
    /// - Returns: False only when the holder is surely gone; true when `ps` cannot tell.
    package func isClaudeLockAlive(pid: Int, start: String?) async -> Bool {
        guard let pid = Int32(exactly: pid), isAlive(pid) else {
            return false
        }
        guard let start else {
            return true
        }
        let request = ProcessRequest(
            executable: "/bin/ps",
            arguments: ["-o", "lstart=", "-p", String(pid)],
            // Claude Code writes the start time in the C locale and UTC.
            environment: ["LC_ALL": "C", "TZ": "UTC"],
            timeout: .seconds(5)
        )
        do {
            let result = try await runner.run(request)
            guard result.succeeded else {
                // `ps` exits non-zero when the pid is gone by now.
                return false
            }
            return Self.normalizedTime(result.stdoutText) == Self.normalizedTime(start)
        } catch {
            // Keep the worktree protected when its holder cannot be checked.
            Self.log.error("ps failed for a Claude lock: \(error.localizedDescription, privacy: .public)")
            return true
        }
    }

    /// Collapses runs of spaces: `ps` pads the day of the month and the end of the line.
    static func normalizedTime(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private struct ClaudeLockKey: Hashable {
        var pid: Int
        var start: String?
    }

    struct ProcessDirectory: Sendable, Hashable {
        var pid: Int32
        var name: String
        /// Real path of the working directory, without a trailing slash.
        var directory: String
    }

    /// Returns the user's processes with their working directories.
    static func processesWithWorkingDirectory() -> [ProcessDirectory] {
        let uid = getuid()
        return allPIDs().compactMap { pid in
            var short = proc_bsdshortinfo()
            let shortSize = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            // Other users' processes are not the user's work, and their paths are not readable anyway.
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, shortSize) == shortSize, short.pbsi_uid == uid
            else {
                return nil
            }
            var paths = proc_vnodepathinfo()
            let pathsSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, pathsSize) == pathsSize,
                let directory = cString(of: paths.pvi_cdir.vip_path), !directory.isEmpty
            else {
                return nil
            }
            return ProcessDirectory(
                pid: pid,
                name: name(of: pid) ?? cString(of: short.pbsi_comm) ?? "",
                directory: directory
            )
        }
    }

    private static func allPIDs() -> [pid_t] {
        // The count grows between the two calls when processes start; spare room avoids a short list.
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else {
            return []
        }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        return Array(pids.prefix(max(0, Int(count)))).filter { $0 > 0 }
    }

    private static func name(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        let length = buffer.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0 else {
            return nil
        }
        return String(validating: buffer.prefix(Int(length)), as: UTF8.self)
    }

    /// Decodes a fixed C character array, such as `vip_path`, up to its first zero byte.
    private static func cString<Tuple>(of tuple: Tuple) -> String? {
        withUnsafeBytes(of: tuple) { bytes in
            String(validating: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
