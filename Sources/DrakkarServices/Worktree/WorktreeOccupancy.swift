import Darwin
import DrakkarCore
import Foundation
import os

/// Which of the processes Drakkar started count as keeping a worktree busy.
package enum DrakkarProcesses: Sendable, Hashable {
    /// None: the app state knows its tabs (`BusyReason.drakkarTab`), and the rest ends with Drakkar's
    /// own work.
    case ignored
    /// Those its tabs run, such as an agent's `npm run test:watch` in a subagent's copy, which no tab of
    /// the copy shows; only the commands Drakkar runs itself (git, setup), its direct children, are not.
    case tabProcesses
    /// Only what quitting Drakkar stops: what its tabs' shells and `claude` run, and the Claude locks
    /// of a `claude` they run. Anyone else's process or lock is left out, since that work goes on
    /// without Drakkar.
    ///
    /// A tab's `login` is Drakkar's child and its shell or `claude` a grandchild, as is a child of a
    /// command Drakkar runs itself, such as a language server's `tsserver` or a git hook: none of them
    /// counts, so an idle shell at its prompt in a copy is not work.
    case stoppedByQuit
}

/// Finds what keeps worktrees busy: processes inside them and the locks on them.
package protocol WorktreeOccupancy: Sendable {
    /// Returns what keeps each worktree busy.
    ///
    /// A process inside a nested worktree counts for every worktree that contains it. Drakkar itself
    /// is never reported, the processes it started only as `own` says.
    ///
    /// - Parameters:
    ///   - worktrees: The worktrees to check, with their locks.
    ///   - own: Which of Drakkar's processes count.
    /// - Returns: The reasons keyed by `worktree.path` as given; every worktree has an entry, empty when idle.
    func busyReasons(of worktrees: [ClassifiedWorktree], own: DrakkarProcesses) async -> [URL: [BusyReason]]

    /// Returns which of `pids` still run.
    ///
    /// A process that keeps a worktree busy exits without telling anyone; asking for its pid is far
    /// cheaper than another ``busyReasons(of:own:)``, which walks every process of the user.
    func runningProcesses(among pids: Set<Int32>) async -> Set<Int32>
}

extension WorktreeOccupancy {
    /// Returns what keeps each worktree busy, none of Drakkar's processes counted.
    package func busyReasons(of worktrees: [ClassifiedWorktree]) async -> [URL: [BusyReason]] {
        await busyReasons(of: worktrees, own: .ignored)
    }
}

/// `WorktreeOccupancy` on libproc and `ps`.
package struct SystemWorktreeOccupancy: WorktreeOccupancy {
    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    private let runner: any ProcessRunner
    private let isAlive: @Sendable (Int32) -> Bool
    private let ownPID: Int32
    private let commandLines: any ProcessCommandLines

    /// Creates the occupancy check.
    ///
    /// - Parameters:
    ///   - runner: Runner for `ps`, which tells a reused pid from the process that took a lock.
    ///   - isAlive: Whether a process with the pid exists.
    ///   - ownPID: Drakkar's own pid: it is never reported, the processes descending from it only as asked.
    ///   - commandLines: Where a busy process's name comes from: the command it was started as.
    package init(
        runner: any ProcessRunner,
        isAlive: @escaping @Sendable (Int32) -> Bool = ClaudeSessionStore.isProcessAlive,
        ownPID: Int32 = getpid(),
        commandLines: any ProcessCommandLines = SystemProcessCommandLines()
    ) {
        self.runner = runner
        self.isAlive = isAlive
        self.ownPID = ownPID
        self.commandLines = commandLines
    }

    package func busyReasons(of worktrees: [ClassifiedWorktree], own: DrakkarProcesses) async -> [URL: [BusyReason]] {
        let snapshot = Self.processesWithWorkingDirectory()
        let processes = snapshot.processes.filter { process in
            switch own {
            case .ignored: !Self.descends(process.pid, from: ownPID, parents: snapshot.parents)
            case .tabProcesses: process.pid != ownPID && snapshot.parents[process.pid] != ownPID
            case .stoppedByQuit:
                Self.generation(of: process.pid, below: ownPID, parents: snapshot.parents).map { $0 > 2 } ?? false
            }
        }
        var lockAlive: [ClaudeLockKey: Bool] = [:]
        // A process inside nested worktrees is found for each; its arguments are read once.
        var names: [Int32: String] = [:]
        var reasons: [URL: [BusyReason]] = [:]
        for entry in worktrees {
            let folder = ClaudeHome.realPath(of: entry.worktree.path)
            var found =
                processes
                .filter { $0.directory == folder || $0.directory.hasPrefix(folder + "/") }
                .map { BusyReason.process(pid: $0.pid, name: name(of: $0, known: &names)) }
            switch entry.lock {
            case .claude(_, _, let pid, _) where own == .stoppedByQuit && !holds(pid, snapshot.parents):
                break
            case .claude(_, _, let pid, let start):
                let key = ClaudeLockKey(pid: pid, start: start)
                if let known = lockAlive[key] {
                    found.append(.claudeLock(alive: known))
                } else {
                    let alive = await isClaudeLockAlive(pid: pid, start: start)
                    lockAlive[key] = alive
                    found.append(.claudeLock(alive: alive))
                }
            case .other where own == .stoppedByQuit:
                break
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

    package func runningProcesses(among pids: Set<Int32>) async -> Set<Int32> {
        pids.filter(isAlive)
    }

    /// True when the `claude` with `pid` that took a lock runs in one of Drakkar's tabs.
    private func holds(_ pid: Int, _ parents: [Int32: Int32]) -> Bool {
        guard let pid = Int32(exactly: pid) else { return false }
        return Self.descends(pid, from: ownPID, parents: parents)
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

    /// True when `ancestor` is `pid` or on its chain of parents.
    ///
    /// A process started by Drakkar stays its descendant while the processes between them live; one that
    /// outlived them belongs to launchd and counts as someone else's.
    static func descends(_ pid: Int32, from ancestor: Int32, parents: [Int32: Int32]) -> Bool {
        generation(of: pid, below: ancestor, parents: parents) != nil
    }

    /// How many parents up `ancestor` is from `pid`: 0 for itself, 1 for its child; `nil` when it is
    /// not on the chain.
    static func generation(of pid: Int32, below ancestor: Int32, parents: [Int32: Int32]) -> Int? {
        var current = pid
        var seen: Set<Int32> = []
        while current > 0, seen.insert(current).inserted {
            if current == ancestor { return seen.count - 1 }
            guard let parent = parents[current] else { return nil }
            current = parent
        }
        return nil
    }

    /// The name a busy process goes by: the command it was started as, read for the few found inside.
    ///
    /// The executable's file name (`proc_name`) is not it: Claude Code runs as its version file, such as
    /// `2.1.310`, both as `claude` and as the `ugrep` its `grep` calls.
    private func name(of process: ProcessDirectory, known: inout [Int32: String]) -> String {
        if let name = known[process.pid] { return name }
        let name = commandLines.arguments(of: process.pid).flatMap { ProcessArguments.programName($0) } ?? process.name
        known[process.pid] = name
        return name
    }

    struct ProcessDirectory: Sendable, Hashable {
        var pid: Int32
        /// The executable's file name, for a process whose arguments cannot be read.
        var name: String
        /// Real path of the working directory, without a trailing slash.
        var directory: String
    }

    /// Returns the user's processes with their working directories, and the parent of every process.
    static func processesWithWorkingDirectory() -> (processes: [ProcessDirectory], parents: [Int32: Int32]) {
        let uid = getuid()
        var parents: [Int32: Int32] = [:]
        var processes: [ProcessDirectory] = []
        for pid in allPIDs() {
            var short = proc_bsdshortinfo()
            let shortSize = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, shortSize) == shortSize else { continue }
            // Every user's process joins the chain: a terminal's `login` between Drakkar and a shell is root's.
            parents[pid] = Int32(bitPattern: short.pbsi_ppid)
            // Other users' processes are not the user's work, and their paths are not readable anyway.
            guard short.pbsi_uid == uid else { continue }
            var paths = proc_vnodepathinfo()
            let pathsSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, pathsSize) == pathsSize,
                let directory = cString(of: paths.pvi_cdir.vip_path), !directory.isEmpty
            else {
                continue
            }
            processes.append(
                ProcessDirectory(
                    pid: pid,
                    name: name(of: pid) ?? cString(of: short.pbsi_comm) ?? "",
                    directory: directory
                )
            )
        }
        return (processes, parents)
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
