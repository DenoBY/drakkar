import DrakkarModel

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The work of a daemon that does not answer and gets SIGKILL: the servers of its gateway, the setups and
/// teardowns, git. Its stop would have ended them; killed, it leaves them running with nobody to answer.
///
/// They are its descendants in its own session. A session and an automation run lead sessions of their own (`setsid`):
/// they, and what runs under them, outlive the daemon, as on a handover.
struct DaemonLeftovers: Equatable {
    /// A process as `/proc/<pid>/stat` tells it.
    struct Process: Equatable {
        let pid: Int32
        let parent: Int32
        let group: Int32
        let session: Int32
    }

    /// The daemon's descendants in its session.
    var processes: Set<Int32> = []
    /// Their process groups that one of them or the daemon leads: a group's member whose leader ended is no
    /// descendant any more, and goes with the group.
    var groups: Set<Int32> = []

    /// How long they have after SIGTERM before SIGKILL.
    static let grace: Duration = .seconds(2)

    /// The work `daemon` leaves among `processes`.
    init(of daemon: Int32, among processes: [Process]) {
        let byPid = Dictionary(processes.map { ($0.pid, $0) }) { first, _ in first }
        guard let session = byPid[daemon]?.session else { return }
        let children = Dictionary(grouping: processes, by: \.parent)
        var next = children[daemon] ?? []
        while let process = next.popLast() {
            guard process.session == session, self.processes.insert(process.pid).inserted else { continue }
            next += children[process.pid] ?? []
        }
        let leaders = self.processes.union([daemon])
        groups = Set(self.processes.compactMap { byPid[$0]?.group }.filter(leaders.contains))
    }

    /// The work `daemon` leaves now, from `/proc`.
    static func of(_ daemon: Int32, table: ProcTable = ProcTable()) -> DaemonLeftovers {
        let processes = table.allPIDs().compactMap { pid -> Process? in
            guard let stat = ProcTable.statFields(try? POSIX.readAll("\(table.root)/\(pid)/stat")) else { return nil }
            return Process(pid: pid, parent: stat.parent, group: stat.group, session: stat.session)
        }
        return DaemonLeftovers(of: daemon, among: processes)
    }

    /// Ends them: SIGTERM, then SIGKILL after ``grace`` to those still there and to their groups.
    func end() async {
        guard !processes.isEmpty else { return }
        for group in groups { kill(-group, SIGTERM) }
        for pid in processes { kill(pid, SIGTERM) }
        let deadline = ContinuousClock.now + Self.grace
        var left = processes
        for pid in processes {
            let rest = deadline - .now
            if rest > .zero, await ProcessEnd.wait(for: pid, upTo: rest) { left.remove(pid) }
        }
        // A group that is gone gives ESRCH; its number stays its own while a member runs.
        for group in groups { kill(-group, SIGKILL) }
        for pid in left { kill(pid, SIGKILL) }
    }
}
