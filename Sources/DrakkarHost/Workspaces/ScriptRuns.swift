import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The runs of setup and teardown going on on the host, by the id their caller gave, so a stop reaches them.
///
/// A stop can come before its run: the two calls go side by side. A run whose stop came first is stopped as it starts.
final class ScriptRuns: Sendable {
    private struct State {
        var running: [UUID: Task<Void, Never>] = [:]
        /// Stops whose run has not come yet, oldest first.
        var early: [UUID] = []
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

    /// Stops the run `id` names, or the one that comes with it.
    func stop(_ id: UUID) {
        let task = state.withLock { state -> Task<Void, Never>? in
            if let task = state.running[id] { return task }
            if !state.early.contains(id) { state.early.append(id) }
            if state.early.count > Self.earlyStops { state.early.removeFirst() }
            return nil
        }
        task?.cancel()
    }

    /// True when no run goes on.
    var isEmpty: Bool { state.withLock { $0.running.isEmpty } }

    private func finished(_ id: UUID) {
        _ = state.withLock { $0.running.removeValue(forKey: id) }
    }
}
