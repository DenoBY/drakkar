import Synchronization

/// The background tasks of an owner, such as a host engine, which its stop ends: work that follows a stream or waits
/// out a time is cancelled, other work runs to its end.
///
/// A task leaves once it ends: the work kept is only what still runs.
package final class TaskBag: Sendable {
    private struct Kept {
        let ended: @Sendable () async -> Void
        let cancel: @Sendable () -> Void
        let follows: Bool
    }

    private struct State {
        var next = 0
        var tasks: [Int: Kept] = [:]
        var isStopped = false
    }

    private let state = Mutex(State())

    package init() {}

    /// Starts `body`, which follows a stream or waits out a time: ``cancelFollowing()`` cancels it, and once that
    /// came, it does not start.
    ///
    /// - Returns: Its task, for a caller that ends it sooner; `nil` when it did not start.
    @discardableResult
    package func follow(_ body: @escaping @Sendable () async -> Void) -> Task<Void, Never>? {
        // Under the lock: a task that ends at once leaves only after it was kept.
        state.withLock { state in
            guard !state.isStopped else { return nil }
            return keep(body, follows: true, in: &state)
        }
    }

    /// Starts `body`, which runs to its end.
    ///
    /// - Returns: Its task, for a caller that waits for its value.
    @discardableResult
    package func run<Value: Sendable>(_ body: @escaping @Sendable () async -> Value) -> Task<Value, Never> {
        state.withLock { keep(body, follows: false, in: &$0) }
    }

    /// Cancels the work that follows, and starts no more of it.
    package func cancelFollowing() {
        let following = state.withLock { state in
            state.isStopped = true
            return state.tasks.values.filter(\.follows).map(\.cancel)
        }
        for cancel in following { cancel() }
    }

    /// Waits until every task has ended, those that start meanwhile too.
    package func ended() async {
        while let ended = state.withLock({ $0.tasks.values.first?.ended }) {
            await ended()
        }
    }

    /// Whether no task runs; for tests.
    package var isEmpty: Bool {
        state.withLock { $0.tasks.isEmpty }
    }

    private func keep<Value: Sendable>(
        _ body: @escaping @Sendable () async -> Value,
        follows: Bool,
        in state: inout State
    ) -> Task<Value, Never> {
        let id = state.next
        state.next += 1
        let task = Task {
            let value = await body()
            self.leave(id)
            return value
        }
        state.tasks[id] = Kept(ended: { _ = await task.value }, cancel: { task.cancel() }, follows: follows)
        return task
    }

    private func leave(_ id: Int) {
        _ = state.withLock { $0.tasks.removeValue(forKey: id) }
    }
}
