import Synchronization

/// Changes of a client's store waiting to go to the host: the changes in a row of one key go as one, a delay
/// after the first, and every send waits for the one before, so the host takes them in the order they were made.
package final class ChangeOutbox<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    /// Sends the change of `key` from `previous` to `latest`.
    package typealias Send = @Sendable (_ key: Key, _ previous: Value, _ latest: Value) async -> Void
    /// Waits for a duration, as `Task.sleep(for:)` does.
    package typealias Sleep = @Sendable (Duration) async throws -> Void

    private struct Waiting {
        /// What each key was before its first change waiting and what it is after its last.
        var changes: [Key: (previous: Value, latest: Value)] = [:]
        /// The order the keys changed in.
        var order: [Key] = []
        var timer: Task<Void, Never>?
        var lastSend: Task<Void, Never>?
    }

    private let delay: Duration
    private let sleep: Sleep
    private let send: Send
    private let waiting = Mutex(Waiting())

    /// Creates an outbox that sends changes `delay` after the first of them with `send`.
    ///
    /// - Parameters:
    ///   - delay: How long after the first of several changes they go out.
    ///   - sleep: Waits out the delay; tests wait on a clock of their own.
    ///   - send: Sends one key's change.
    package init(
        delay: Duration,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        send: @escaping Send
    ) {
        self.delay = delay
        self.sleep = sleep
        self.send = send
    }

    /// Adds the change of `key` from `previous` to `latest`.
    ///
    /// A change of a key already waiting joins it: what goes out is from the first change's `previous` to the
    /// last's `latest`.
    package func keep(_ latest: Value, key: Key, previous: Value) {
        waiting.withLock { waiting in
            if let first = waiting.changes[key] {
                waiting.changes[key] = (first.previous, latest)
            } else {
                waiting.changes[key] = (previous, latest)
                waiting.order.append(key)
            }
            guard waiting.timer == nil else { return }
            let delay = delay
            let sleep = sleep
            // Holds the outbox until then: what was kept goes out even if nothing else holds it.
            waiting.timer = Task { [self] in
                try? await sleep(delay)
                guard !Task.isCancelled else { return }
                _ = sendWaiting()
            }
        }
    }

    /// A change taken out unsent: its key, what it was before its first change and what it is after its last.
    package struct Taken: Sendable {
        package var key: Key
        package var previous: Value
        package var latest: Value
    }

    /// Takes what waits out of the outbox unsent, in the order the keys changed.
    package func takeWaiting() -> [Taken] {
        waiting.withLock { waiting in
            waiting.timer?.cancel()
            waiting.timer = nil
            defer {
                waiting.changes = [:]
                waiting.order = []
            }
            return waiting.order.compactMap { key in
                waiting.changes[key].map { Taken(key: key, previous: $0.previous, latest: $0.latest) }
            }
        }
    }

    /// Sends what waits and returns once every change made before is sent.
    package func flush() async {
        await sendWaiting().value
    }

    /// Runs `work` once what waits is sent, before any change made after: a change of another shape, in its
    /// place among the others.
    package func then(_ work: @escaping @Sendable () async -> Void) {
        _ = sendWaiting(then: work)
    }

    /// Starts sending what waits, after the send before it, then `work`.
    ///
    /// - Returns: The send, done once each change has its answer.
    private func sendWaiting(then work: (@Sendable () async -> Void)? = nil) -> Task<Void, Never> {
        waiting.withLock { waiting in
            waiting.timer?.cancel()
            waiting.timer = nil
            let changes = waiting.order.compactMap { key in waiting.changes[key].map { (key, $0) } }
            waiting.changes = [:]
            waiting.order = []
            let previous = waiting.lastSend
            let send = send
            let task = Task {
                await previous?.value
                for (key, change) in changes { await send(key, change.previous, change.latest) }
                await work?()
            }
            waiting.lastSend = task
            return task
        }
    }
}
