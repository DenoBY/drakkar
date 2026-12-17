import Synchronization

/// The background tasks of an owner, such as a host engine, which its stop ends: work that follows a stream or waits
/// out a time is cancelled, other work runs to its end.
///
/// A task leaves once it ends: the work kept is only what still runs.
package final class TaskBag: Sendable {
    private struct Kept {
        let task: Task<Void, Never>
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
    /// - Returns: Whether it started.
    @discardableResult
    package func follow(_ body: @escaping @Sendable () async -> Void) -> Bool {
        start(body, follows: true)
    }

    /// Starts `body`, which runs to its end.
    package func run(_ body: @escaping @Sendable () async -> Void) {
        _ = start(body, follows: false)
    }

    /// Cancels the work that follows, and starts no more of it.
    package func cancelFollowing() {
        let following = state.withLock { state in
            state.isStopped = true
            return state.tasks.values.filter(\.follows).map(\.task)
        }
        for task in following { task.cancel() }
    }

    /// Waits until every task has ended, those that start meanwhile too.
    package func ended() async {
        while let task = state.withLock({ $0.tasks.values.first?.task }) {
            await task.value
        }
    }

    /// Whether no task runs; for tests.
    package var isEmpty: Bool {
        state.withLock { $0.tasks.isEmpty }
    }

    private func start(_ body: @escaping @Sendable () async -> Void, follows: Bool) -> Bool {
        // Under the lock: a task that ends at once leaves only after it was kept.
        state.withLock { state in
            guard !follows || !state.isStopped else { return false }
            let id = state.next
            state.next += 1
            let task = Task {
                await body()
                self.leave(id)
            }
            state.tasks[id] = Kept(task: task, follows: follows)
            return true
        }
    }

    private func leave(_ id: Int) {
        _ = state.withLock { $0.tasks.removeValue(forKey: id) }
    }
}
