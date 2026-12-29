import Synchronization

package final class WaitableState<Value: Sendable>: Sendable {
    private struct Held {
        var value: Value
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let held: Mutex<Held>

    package init(_ value: Value) {
        held = Mutex(Held(value: value))
    }

    /// Wakes no one that waits: ``change(_:)`` does.
    package func withLock<Result: Sendable>(_ body: (inout Value) -> Result) -> Result {
        held.withLock { body(&$0.value) }
    }

    package func change(_ body: (inout Value) -> Void) {
        let waiting = held.withLock { held in
            body(&held.value)
            defer { held.waiting = [] }
            return held.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    /// Waits for one change, whatever it is, or returns at once when `isWaiting` is false or the task is cancelled.
    package func changed(while isWaiting: @Sendable (Value) -> Bool) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let goesOn = held.withLock { held in
                    guard !Task.isCancelled, isWaiting(held.value) else { return true }
                    held.waiting.append(continuation)
                    return false
                }
                if goesOn { continuation.resume() }
            }
        } onCancel: {
            change { _ in }
        }
    }
}
