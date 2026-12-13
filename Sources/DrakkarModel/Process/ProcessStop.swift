import Synchronization

/// A stop of a program whose caller reads on to its end: the runner ends the program as on a cancel, SIGTERM and then
/// SIGKILL after the request's grace, and the stream still ends with its exit, which tells the caller it is gone.
///
/// One stop may go with several runs one after another, such as a version check and then the program itself.
package final class ProcessStop: Sendable, Hashable {
    private struct State {
        var isStopped = false
        var handler: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    package init() {}

    /// Whether ``stop()`` came.
    package var isStopped: Bool {
        state.withLock { $0.isStopped }
    }

    /// Ends the program running with it, and any started with it after.
    package func stop() {
        let handler = state.withLock { state -> (@Sendable () -> Void)? in
            guard !state.isStopped else { return nil }
            state.isStopped = true
            return state.handler
        }
        handler?()
    }

    /// Calls `handler` once the stop comes, at once if it came already: for the runner of the program, in place of the
    /// handler of a run before it.
    package func whenStopped(_ handler: @escaping @Sendable () -> Void) {
        let isStopped = state.withLock { state in
            if !state.isStopped { state.handler = handler }
            return state.isStopped
        }
        if isStopped { handler() }
    }

    package static func == (lhs: ProcessStop, rhs: ProcessStop) -> Bool { lhs === rhs }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
