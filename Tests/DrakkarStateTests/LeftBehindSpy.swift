import DrakkarHost
import DrakkarModel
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
