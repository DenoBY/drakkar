import DrakkarModel
import Synchronization

/// The setup and teardown commands running on the machine, which end with the engine.
///
/// On a server without systemd nothing else ends them with the daemon. A session's programs and an automation's run
/// are none of them: they outlive the daemon, a handover too.
final class ScriptProcesses: Sendable {
    private struct Run {
        let stop: ProcessStop
        let cancel: @Sendable () -> Void
    }

    private struct State {
        var next = 0
        var running: [Int: Run] = [:]
        var isStopped = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// Runs `body` in a task of its own with the stop of its command, which ``stopAll()`` reaches.
    ///
    /// Once that came, the stop is given stopped. A cancel of the caller cancels the task.
    ///
    /// - Returns: What `body` returned.
    func run<Value: Sendable>(_ body: @escaping @Sendable (ProcessStop) async -> Value) async -> Value {
        let stop = ProcessStop()
        let (id, task, isStopped) = state.withLock { state in
            let id = state.next
            state.next += 1
            let task = Task { await body(stop) }
            state.running[id] = Run(stop: stop, cancel: { task.cancel() })
            return (id, task, state.isStopped)
        }
        if isStopped { stop.stop() }
        let value = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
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
    ///
    /// A cancel of the wait cancels the tasks still running: a runner that does not answer a stop ends with its reader.
    func stopAll() async {
        let stops = state.withLock { state in
            state.isStopped = true
            return state.running.values.map(\.stop)
        }
        for stop in stops { stop.stop() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (ended: CheckedContinuation<Void, Never>) in
                let isEmpty = state.withLock { state in
                    if !state.running.isEmpty { state.waiting.append(ended) }
                    return state.running.isEmpty
                }
                if isEmpty { ended.resume() }
            }
        } onCancel: {
            for cancel in state.withLock({ $0.running.values.map(\.cancel) }) { cancel() }
        }
    }
}
