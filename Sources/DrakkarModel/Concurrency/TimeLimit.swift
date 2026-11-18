import Synchronization

/// Work raced against a timer, without a task group: in the races of `connection_call` and `connection_list` a group's
/// child handed its result to a group already gone, and the app stopped with "Pure virtual function called!" in
/// `TaskGroup::offer`.
package enum TimeLimit {
    /// Runs `work` in a task of its own and gives its result, or `nil` once `limit` passed first.
    ///
    /// The one that loses is cancelled. A cancelled caller cancels both and gets `nil` at once.
    ///
    /// - Parameters:
    ///   - limit: How long `work` has.
    ///   - work: The work; cancelled when the time is up, it may still run a while, and what it gives then is dropped.
    /// - Returns: What `work` gave, `nil` when the time ran out or the caller was cancelled first.
    package static func run<Value: Sendable>(
        within limit: Duration,
        _ work: @escaping @Sendable () async -> Value
    ) async -> Value? {
        let race = TimeRace<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
                race.start(continuation)
                race.hold(
                    Task { race.finish(await work()) },
                    Task {
                        try? await Task.sleep(for: limit)
                        race.finish(nil)
                    }
                )
            }
        } onCancel: {
            race.cancel()
        }
    }
}

/// The continuation of one ``TimeLimit/run(within:_:)``, resumed once by whichever of the work and the timer ends first.
private final class TimeRace<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value?, Never>?
        var tasks: [Task<Void, Never>] = []
        var isOver = false
        var isCancelled = false
    }

    private let state = Mutex(State())

    /// Takes the caller's continuation; a caller cancelled already gets `nil` at once.
    func start(_ continuation: CheckedContinuation<Value?, Never>) {
        let isCancelled = state.withLock { state -> Bool in
            guard !state.isCancelled else { return true }
            state.continuation = continuation
            return false
        }
        if isCancelled { continuation.resume(returning: nil) }
    }

    /// Keeps the work's and the timer's tasks to cancel; cancels them at once when the race ended or the caller was
    /// cancelled before they were kept.
    func hold(_ work: Task<Void, Never>, _ timer: Task<Void, Never>) {
        let isLate = state.withLock { state -> Bool in
            guard !state.isOver, !state.isCancelled else { return true }
            state.tasks = [work, timer]
            return false
        }
        if isLate {
            work.cancel()
            timer.cancel()
        }
    }

    /// Gives `value` to the caller unless the other side did; the loser is cancelled.
    func finish(_ value: Value?) {
        let (waiting, tasks) = state.withLock { state in
            defer {
                state.continuation = nil
                state.tasks = []
                state.isOver = true
            }
            return (state.continuation, state.tasks)
        }
        guard let waiting else { return }
        for task in tasks { task.cancel() }
        waiting.resume(returning: value)
    }

    /// Cancels both sides and gives the caller `nil` at once, unless the race already ended: what the cancelled work
    /// still gives is dropped.
    func cancel() {
        let (waiting, tasks) = state.withLock { state in
            defer {
                state.isCancelled = true
                state.continuation = nil
                state.tasks = []
                state.isOver = true
            }
            return (state.continuation, state.tasks)
        }
        for task in tasks { task.cancel() }
        waiting?.resume(returning: nil)
    }
}
