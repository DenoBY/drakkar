import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// What keeps the host's worktrees busy and what agents left running there, from the machine's processes and the
/// agents' probes of their locks.
package struct MachineProcesses: WorktreeOccupancy, LeftBehindProcesses {
    private let table: any ProcessTable
    private let probes: [AgentKind: any AgentCopyProbe]
    private let ownPID: Int32
    private let ownGroup: Int32
    private let grace: Duration

    /// Reads the processes of `table`.
    ///
    /// - Parameters:
    ///   - table: The machine's processes.
    ///   - probes: Each agent's probe, which tells whether the process that took its lock still runs; a lock of an
    ///     agent without one stays protected.
    ///   - ownPID: The host's own pid, Drakkar's on this Mac: it is never reported, the processes descending from it
    ///     only as asked.
    ///   - grace: How long a process left running may take to end after SIGTERM before it gets SIGKILL.
    package init(
        table: any ProcessTable,
        probes: [AgentKind: any AgentCopyProbe] = [:],
        ownPID: Int32 = getpid(),
        grace: Duration = .seconds(3)
    ) {
        self.table = table
        self.probes = probes
        self.ownPID = ownPID
        self.grace = grace
        ownGroup = getpgrp()
    }

    /// Returns whether a process with `pid` exists, the user's own or not.
    package static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    // MARK: - Occupancy

    package func busyReasons(of worktrees: [ClassifiedWorktree], own: DrakkarProcesses) async -> [URL: [BusyReason]] {
        let snapshot = table.snapshot()
        let processes = snapshot.processes.filter { process in
            switch own {
            case .ignored: !Self.descends(process.pid, from: ownPID, parents: snapshot.parents)
            case .tabProcesses: process.pid != ownPID && snapshot.parents[process.pid] != ownPID
            case .stoppedByQuit:
                Self.generation(of: process.pid, below: ownPID, parents: snapshot.parents).map { $0 > 2 } ?? false
            }
        }
        var lockAlive: [AgentLock: Bool] = [:]
        // A process inside nested worktrees is found for each; its arguments are read once.
        var names: [Int32: String] = [:]
        var reasons: [URL: [BusyReason]] = [:]
        for entry in worktrees {
            let folder = WorktreePaths.realPath(entry.worktree.path)
            var found =
                processes
                .filter { $0.directory == folder || $0.directory.hasPrefix(folder + "/") }
                .map { BusyReason.process(pid: $0.pid, name: name(of: $0, known: &names)) }
            switch entry.lock {
            case .agentLock(let lock) where own == .stoppedByQuit && !holds(lock.pid, snapshot.parents):
                break
            case .agentLock(let lock):
                if let known = lockAlive[lock] {
                    found.append(.agentLock(agent: lock.agent, alive: known))
                } else {
                    let alive = await probes[lock.agent]?.isHolderAlive(lock) ?? true
                    lockAlive[lock] = alive
                    found.append(.agentLock(agent: lock.agent, alive: alive))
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
        pids.filter(Self.isAlive)
    }

    /// True when the agent with `pid` that took a lock runs in one of Drakkar's tabs.
    private func holds(_ pid: Int, _ parents: [Int32: Int32]) -> Bool {
        guard let pid = Int32(exactly: pid) else { return false }
        return Self.descends(pid, from: ownPID, parents: parents)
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
    private func name(of process: ProcessSnapshot.Process, known: inout [Int32: String]) -> String {
        if let name = known[process.pid] { return name }
        let name = table.arguments(of: process.pid).flatMap { ProcessArguments.programName($0) } ?? process.name
        known[process.pid] = name
        return name
    }

    // MARK: - Left behind

    @concurrent
    package func marked(among pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async
        -> Set<Int32>
    {
        find(among: pids, carrying: variable, oneOf: values)
    }

    package func stop(_ pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async -> Set<Int32> {
        let marked = await marked(among: pids, carrying: variable, oneOf: values)
        guard !marked.isEmpty else { return [] }
        signal(marked, SIGTERM)
        signal(marked, SIGHUP)
        if await gone(marked, within: grace) { return [] }
        // Asked again: a pid freed meanwhile may be another program's now.
        let still = await self.marked(among: marked.filter(Self.isAlive), carrying: variable, oneOf: values)
        signal(still, SIGKILL)
        _ = await gone(still, within: .seconds(2))
        return marked.filter(Self.isAlive)
    }

    private func find(among pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) -> Set<Int32> {
        guard !values.isEmpty else { return [] }
        let uid = getuid()
        let table = table
        func lookup(_ pid: Int32) -> EnvironmentLookup {
            guard table.owner(of: pid) == uid else { return .unreadable }
            return table.environmentValue(variable, of: pid)
        }
        var groups: [Int32: Bool] = [:]
        return pids.filter { pid in
            guard pid > 1, table.owner(of: pid) == uid else { return false }
            switch lookup(pid) {
            case .value(let value): return values.contains(value)
            case .unset: return false
            case .unreadable: break
            }
            let group = getpgid(pid)
            // Drakkar's own group holds what it runs itself, which carries no token of its agents.
            guard group > 1, group != ownGroup else { return false }
            if let known = groups[group] { return known }
            let marked = table.members(ofGroup: group).contains { member in
                guard member != pid, case .value(let value) = lookup(member) else { return false }
                return values.contains(value)
            }
            groups[group] = marked
            return marked
        }
    }

    /// Sends `signal` to each group made only of `pids`, and to each other pid by itself.
    private func signal(_ pids: Set<Int32>, _ signal: Int32) {
        var groups: Set<Int32> = []
        var singles: Set<Int32> = []
        for pid in pids {
            let group = getpgid(pid)
            // Drakkar's own group, one shared with a process not stopped, such as the claude that started
            // the command, or one whose processes cannot be read gets no signal: only the process does.
            let members = group > 1 && group != ownGroup ? table.members(ofGroup: group) : []
            if members.contains(pid), members.isSubset(of: pids) {
                groups.insert(group)
            } else {
                singles.insert(pid)
            }
        }
        for group in groups { killpg(group, signal) }
        for pid in singles { kill(pid, signal) }
    }

    /// Waits until none of `pids` runs; true when they all went within `limit`, false at once when the
    /// task is cancelled.
    private func gone(_ pids: Set<Int32>, within limit: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while pids.contains(where: Self.isAlive) {
            guard clock.now < deadline else { return false }
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return false
            }
        }
        return true
    }
}
