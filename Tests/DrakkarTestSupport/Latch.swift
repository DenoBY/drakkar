import Synchronization

/// A gate the test opens and closes: ``wait()`` returns at once while it is open and holds while it is closed.
///
/// A held wait ends on the test's cancellation too, so a test the hang guard cancels does not stay held, unless the
/// test needs a wait that cancellation does not end.
package final class Latch: Sendable {
    private struct State {
        var isOpen: Bool
        var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
        var next = 0
    }

    private let state: Mutex<State>
    private let endsOnCancellation: Bool

    /// Creates the gate, closed unless `isOpen`; its waits end on cancellation unless `endsOnCancellation` is false.
    package init(isOpen: Bool = false, endsOnCancellation: Bool = true) {
        state = Mutex(State(isOpen: isOpen))
        self.endsOnCancellation = endsOnCancellation
    }

    /// Whether ``wait()`` passes at once.
    package var isOpen: Bool { state.withLock { $0.isOpen } }

    /// Returns once the gate is open, or the task is cancelled when waits end on cancellation.
    package func wait() async {
        let id = state.withLock { state in
            defer { state.next += 1 }
            return state.next
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let passes = state.withLock { state in
                    if state.isOpen || (endsOnCancellation && Task.isCancelled) { return true }
                    state.waiters[id] = continuation
                    return false
                }
                if passes { continuation.resume() }
            }
        } onCancel: {
            guard endsOnCancellation else { return }
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume()
        }
    }

    /// Opens the gate and lets every held wait go.
    package func open() {
        let waiters = state.withLock { state in
            state.isOpen = true
            defer { state.waiters = [:] }
            return state.waiters.values
        }
        for waiter in waiters { waiter.resume() }
    }

    /// Closes the gate: later waits hold until the next ``open()``.
    package func close() {
        state.withLock { $0.isOpen = false }
    }
}
