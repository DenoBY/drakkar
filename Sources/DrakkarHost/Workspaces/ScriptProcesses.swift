import DrakkarModel
import Synchronization

/// The setup and teardown commands running on the machine, which end with the engine.
///
/// On a server without systemd nothing else ends them with the daemon. A session's programs and an automation's run
/// are none of them: they outlive the daemon, a handover too.
final class ScriptProcesses: Sendable {
    private struct State {
        var next = 0
        var running: [Int: ProcessStop] = [:]
        var isStopped = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// Runs `body` with the stop of its command, which ``stopAll()`` reaches; once that came, the stop is given
    /// stopped.
    ///
    /// - Returns: What `body` returned.
    func run<Value: Sendable>(_ body: (ProcessStop) async -> Value) async -> Value {
        let stop = ProcessStop()
        let (id, isStopped) = state.withLock { state in
            let id = state.next
            state.next += 1
            state.running[id] = stop
            return (id, state.isStopped)
        }
        if isStopped { stop.stop() }
        let value = await body(stop)
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.running[id] = nil
            guard state.running.isEmpty else { return [] }
            defer { state.waiting = [] }
            return state.waiting
        }
        for waiter in waiting { waiter.resume() }
        return value
    }

    /// Stops every command running and each that starts from now on, and returns once those running ended.
    func stopAll() async {
        let stops = state.withLock { state in
            state.isStopped = true
            return Array(state.running.values)
        }
        for stop in stops { stop.stop() }
        await withCheckedContinuation { (ended: CheckedContinuation<Void, Never>) in
            let isEmpty = state.withLock { state in
                if !state.running.isEmpty { state.waiting.append(ended) }
                return state.running.isEmpty
            }
            if isEmpty { ended.resume() }
        }
    }
}
