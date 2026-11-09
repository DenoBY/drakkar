import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The runs of setup and teardown going on on the host, by the id their caller gave, so a stop reaches them.
///
/// A stop can come before its run: the two calls go side by side. A run whose stop came first is stopped as it starts.
///
/// A removal or a purge is a job of several parts, its teardowns: a stop of the job reaches only them, the part
/// running and each one after, never its git and files, which a stop midway would leave half done.
final class ScriptRuns: Sendable {
    private struct State {
        var running: [UUID: Task<Void, Never>] = [:]
        /// Stops whose run has not come yet, oldest first.
        var early: [UUID] = []
        /// The part each job runs now, as its cancel.
        var parts: [UUID: @Sendable () -> Void] = [:]
        /// Jobs stopped: each part they start from then on is stopped as it starts.
        var stopped: Set<UUID> = []
    }

    /// Stops kept for runs that have not come; a stop whose run never comes is dropped past them.
    static let earlyStops = 64

    private let state = Mutex(State())

    /// Starts `body` as the run `id` names, which a stop then reaches.
    func start(_ id: UUID, _ body: @escaping @Sendable () async -> Void) {
        state.withLock { state in
            // Created under the lock: the run's end, which takes the lock, comes after it is registered.
            let task = Task {
                await body()
                self.finished(id)
            }
            if let early = state.early.firstIndex(of: id) {
                state.early.remove(at: early)
                task.cancel()
            }
            state.running[id] = task
        }
    }

    /// Stops the run `id` names, or the one that comes with it; for a job, its part running and every one after.
    func stop(_ id: UUID) {
        let cancel = state.withLock { state -> (@Sendable () -> Void)? in
            if let task = state.running[id] { return { task.cancel() } }
            if let part = state.parts[id] {
                state.stopped.insert(id)
                return part
            }
            if !state.early.contains(id) { state.early.append(id) }
            if state.early.count > Self.earlyStops { state.early.removeFirst() }
            return nil
        }
        cancel?()
    }

    /// Runs `body` as a part of the job `id` names, in a task of its own that a stop of the job cancels.
    ///
    /// - Returns: What `body` returned.
    func part<Value: Sendable>(of id: UUID, _ body: @escaping @Sendable () async -> Value) async -> Value {
        let task = Task { await body() }
        let isStopped = state.withLock { state in
            if let early = state.early.firstIndex(of: id) {
                state.early.remove(at: early)
                state.stopped.insert(id)
            }
            state.parts[id] = { task.cancel() }
            return state.stopped.contains(id)
        }
        if isStopped { task.cancel() }
        let value = await task.value
        _ = state.withLock { $0.parts.removeValue(forKey: id) }
        return value
    }

    /// Forgets the job `id` names, which ended: a later stop of it stops nothing.
    func end(_ id: UUID) {
        state.withLock { state in
            state.stopped.remove(id)
            state.early.removeAll { $0 == id }
        }
    }

    /// True when no run or part goes on.
    var isEmpty: Bool { state.withLock { $0.running.isEmpty && $0.parts.isEmpty } }

    private func finished(_ id: UUID) {
        _ = state.withLock { $0.running.removeValue(forKey: id) }
    }
}
