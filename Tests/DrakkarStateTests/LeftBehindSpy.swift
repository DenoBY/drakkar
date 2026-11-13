import DrakkarHost
import DrakkarModel
import Foundation
import Synchronization

/// The real finder that lets a test act right after Drakkar stopped what agents left running, before the
/// Delete that stopped them goes on.
final class LeftBehindSpy: LeftBehindProcesses {
    let inner = MachineProcesses.onThisMac()
    /// Called once after the next stop, before it returns.
    let afterStop = Mutex<(@Sendable () async -> Void)?>(nil)

    func marked(among pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async -> Set<Int32> {
        await inner.marked(among: pids, carrying: variable, oneOf: values)
    }

    func stop(_ pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async -> Set<Int32> {
        let running = await inner.stop(pids, carrying: variable, oneOf: values)
        if let hook = afterStop.withLock({ hook in
            defer { hook = nil }; return hook
        }) {
            await hook()
        }
        return running
    }
}

/// The services' check of what keeps worktrees busy, or one of a machine that is not reached.
final class OccupancySpy: WorktreeOccupancy {
    let inner = Mutex<(any WorktreeOccupancy)?>(nil)
    /// Whether the machine is out of reach: each worktree comes back unchecked.
    let unreached = Mutex(false)

    func busyReasons(of worktrees: [ClassifiedWorktree], own: DrakkarProcesses) async -> [URL: [BusyReason]] {
        guard !unreached.withLock({ $0 }), let inner = inner.withLock({ $0 }) else {
            return Dictionary(worktrees.map { ($0.worktree.path, [BusyReason.unchecked]) }) { first, _ in first }
        }
        return await inner.busyReasons(of: worktrees, own: own)
    }

    func runningProcesses(among pids: Set<Int32>) async -> Set<Int32> {
        guard let inner = inner.withLock({ $0 }) else { return pids }
        return await inner.runningProcesses(among: pids)
    }
}
