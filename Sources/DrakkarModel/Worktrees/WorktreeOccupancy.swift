#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Which of the processes Drakkar started count as keeping a worktree busy.
package enum DrakkarProcesses: Sendable, Hashable, Codable {
    /// None: the app state knows its tabs (`BusyReason.drakkarTab`), and the rest ends with Drakkar's
    /// own work.
    case ignored
    /// Those its tabs run, such as an agent's `npm run test:watch` in a subagent's copy, which no tab of
    /// the copy shows; only the commands Drakkar runs itself (git, setup), its direct children, are not.
    case tabProcesses
    /// Only what quitting Drakkar stops: what its tabs' shells and agents run, and the locks of an
    /// agent they run. Anyone else's process or lock is left out, since that work goes on without
    /// Drakkar.
    ///
    /// A tab's `login` is Drakkar's child and its shell or agent a grandchild, as is a child of a
    /// command Drakkar runs itself, such as a language server's `tsserver` or a git hook: none of them
    /// counts, so an idle shell at its prompt in a copy is not work.
    case stoppedByQuit
}

/// Finds what keeps worktrees busy on their machine: processes inside them and the locks on them.
package protocol WorktreeOccupancy: Sendable {
    /// Returns what keeps each worktree busy.
    ///
    /// A process inside a nested worktree counts for every worktree that contains it. Drakkar itself
    /// is never reported, the processes it started only as `own` says.
    ///
    /// - Parameters:
    ///   - worktrees: The worktrees to check, with their locks.
    ///   - own: Which of Drakkar's processes count.
    /// - Returns: The reasons keyed by `worktree.path` as given; every worktree has an entry, empty when idle or
    ///   when the machine cannot be asked: what would remove one is refused there all the same.
    func busyReasons(of worktrees: [ClassifiedWorktree], own: DrakkarProcesses) async -> [URL: [BusyReason]]

    /// Returns which of `pids` still run.
    ///
    /// A process that keeps a worktree busy exits without telling anyone; asking for its pid is far
    /// cheaper than another ``busyReasons(of:own:)``, which walks every process of the user. When the machine
    /// cannot be asked, every one still runs.
    func runningProcesses(among pids: Set<Int32>) async -> Set<Int32>
}

extension WorktreeOccupancy {
    /// Returns what keeps each worktree busy, none of Drakkar's processes counted.
    package func busyReasons(of worktrees: [ClassifiedWorktree]) async -> [URL: [BusyReason]] {
        await busyReasons(of: worktrees, own: .ignored)
    }
}

/// Finds and stops processes that outlived whoever started them, such as a command an agent left running in
/// the background of a workspace that is being deleted.
///
/// Such a process is told by a variable its starter put in the environment, such as `DRAKKAR_TOKEN`. macOS
/// shows no environment of Apple's own programs (`/usr/bin/tail`, `/bin/sleep`), so one of those counts when
/// a process of its process group carries the variable: the shell that started a pipeline gave it its group,
/// as `tail -f log | grep FAIL &` run by Claude Code, whose `grep` is its own `ugrep`. A process whose
/// environment reads without the variable is someone else's, whatever its group.
package protocol LeftBehindProcesses: Sendable {
    /// Returns those of `pids` that are the user's and carry `variable` with one of `values`, themselves or,
    /// when their environment is hidden, through their process group.
    ///
    /// - Parameters:
    ///   - pids: The processes to look at.
    ///   - variable: The variable that marks them, such as `DRAKKAR_TOKEN`.
    ///   - values: The values it may have.
    /// - Returns: The marked processes; none when the machine cannot be asked.
    func marked(among pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async -> Set<Int32>

    /// Stops those of `pids` that are still marked as ``marked(among:carrying:oneOf:)`` finds them, and
    /// returns once they are gone or the wait is over.
    ///
    /// One no longer marked is a reused pid and is left alone. Each gets SIGTERM and SIGHUP, and SIGKILL
    /// when it is still there after a grace period and still marked; its whole process group does when
    /// every process of the group is one of those stopped.
    ///
    /// - Parameters:
    ///   - pids: The processes to stop.
    ///   - variable: The variable that marks them.
    ///   - values: The values it may have.
    /// - Returns: The marked processes still running; every one of `pids` when the machine cannot be asked.
    func stop(_ pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async -> Set<Int32>
}
