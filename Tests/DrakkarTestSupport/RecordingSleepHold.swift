import DrakkarModel
import Synchronization

/// A hold that keeps what the engine asked of it.
package final class RecordingSleepHold: SleepHold {
    private let state = Mutex<(reason: String?, holds: Int)>((nil, 0))

    /// Whether the hold is refused, as by a machine that does not let it.
    package let refuses = Mutex(false)

    package init() {}

    package func hold(reason: String) -> Bool {
        state.withLock { state in
            guard !refuses.withLock({ $0 }) else { return false }
            if state.reason == nil { state.holds += 1 }
            state.reason = reason
            return true
        }
    }

    package func release() {
        state.withLock { $0.reason = nil }
    }

    /// The reason held for, `nil` while not held.
    package var reason: String? { state.withLock { $0.reason } }
    package var isHeld: Bool { reason != nil }
    /// How many times the hold was taken from released.
    package var holds: Int { state.withLock { $0.holds } }
}
