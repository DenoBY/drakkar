import Synchronization

/// The output of a running program on its way to the caller, held back when the caller reads slowly: a runner
/// stops reading the program's pipes while more than ``limit`` bytes wait, so the program itself waits on a full pipe
/// rather than its output piling up in memory.
///
/// ``events`` is the caller's stream: it ends after ``finish(throwing:)`` once everything before it was read. A caller
/// that leaves first, by cancelling or by dropping the stream, is told to the runner once
/// (``whenConsumerLeaves(_:)``), which stops the program; what waits is dropped, and so is what comes after.
package final class ProcessOutput: Sendable {
    /// Bytes of stdout and stderr that may wait for the caller before the runner stops reading.
    package static let defaultLimit = 4 * 1024 * 1024

    private struct State {
        var queued: [ProcessEvent] = []
        var bytes = 0
        var end: (any Error)??
        /// The caller read the end.
        var delivered = false
        /// The caller left before the end.
        var gone = false
        var reader: CheckedContinuation<Void, Never>?
        var roomWaiters: [CheckedContinuation<Void, Never>] = []
        var left: (@Sendable () -> Void)?
    }

    package let limit: Int
    private let state = Mutex(State())

    package init(limit: Int = defaultLimit) {
        self.limit = limit
    }

    /// The caller's stream of the program's output, then its exit; take it once.
    package var events: AsyncThrowingStream<ProcessEvent, any Error> {
        let watch = Departure(output: self)
        return AsyncThrowingStream { [watch] in
            // Held by the stream: when the caller drops it, the watch tells that the caller left.
            _ = watch
            return try await withTaskCancellationHandler {
                try await self.next()
            } onCancel: {
                self.consumerLeft()
            }
        }
    }

    // MARK: - Runner

    /// Whether fewer than ``limit`` bytes wait: the runner may read on.
    ///
    /// True once the caller left, whose output is dropped.
    package var hasRoom: Bool {
        state.withLock { $0.gone || $0.bytes < limit }
    }

    /// The bytes of stdout and stderr that wait for the caller.
    package var waitingBytes: Int {
        state.withLock { $0.bytes }
    }

    /// Whether the runner ended the stream: what waits is all there will be.
    package var isFinished: Bool {
        state.withLock { $0.end != nil }
    }

    /// Returns once fewer than ``limit`` bytes wait, or the caller left.
    package func waitForRoom() async {
        await withCheckedContinuation { waiter in
            let ready = state.withLock { state in
                guard !state.gone, state.bytes >= limit else { return true }
                state.roomWaiters.append(waiter)
                return false
            }
            if ready { waiter.resume() }
        }
    }

    /// Queues an event for the caller; never drops one, however many wait, unless the caller left.
    package func yield(_ event: ProcessEvent) {
        let reader = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.gone, state.end == nil else { return nil }
            state.queued.append(event)
            state.bytes += Self.size(of: event)
            defer { state.reader = nil }
            return state.reader
        }
        reader?.resume()
    }

    /// Ends the stream after what was queued: with `error`, or after the exit.
    ///
    /// The handler of ``whenConsumerLeaves(_:)`` goes with it: the program is done, and a handler that holds the
    /// runner, which holds this output, would keep both and the program's pipes for good.
    package func finish(throwing error: (any Error)? = nil) {
        let (reader, left) = state.withLock { state -> (CheckedContinuation<Void, Never>?, (@Sendable () -> Void)?) in
            guard state.end == nil else { return (nil, nil) }
            state.end = .some(error)
            defer {
                state.reader = nil
                state.left = nil
            }
            return (state.reader, state.left)
        }
        // Released here, outside the lock: its captures may end their lives with it.
        _ = left
        reader?.resume()
    }

    /// Calls `handler` once if the caller leaves before the stream ends, at once if it left already; never once the
    /// runner ended the stream.
    package func whenConsumerLeaves(_ handler: @escaping @Sendable () -> Void) {
        let leftAlready = state.withLock { state in
            guard !state.gone else { return true }
            if state.end == nil { state.left = handler }
            return false
        }
        if leftAlready { handler() }
    }

    // MARK: - Caller

    private enum Step {
        case event(ProcessEvent, [CheckedContinuation<Void, Never>])
        case end((any Error)?)
        case wait
    }

    private func next() async throws -> ProcessEvent? {
        while true {
            switch take() {
            case .event(let event, let waiters):
                for waiter in waiters { waiter.resume() }
                return event
            case .end(let error):
                if let error { throw error }
                return nil
            case .wait:
                await withCheckedContinuation { reader in
                    let ready = state.withLock { state in
                        guard state.queued.isEmpty, state.end == nil, !state.gone else { return true }
                        state.reader = reader
                        return false
                    }
                    if ready { reader.resume() }
                }
            }
        }
    }

    /// The next event, the end, or that there is nothing yet; with the runner's waits that may go on.
    private func take() -> Step {
        state.withLock { state in
            if state.gone { return .end(nil) }
            if !state.queued.isEmpty {
                let event = state.queued.removeFirst()
                state.bytes -= Self.size(of: event)
                guard state.bytes < limit else { return .event(event, []) }
                defer { state.roomWaiters = [] }
                return .event(event, state.roomWaiters)
            }
            if let end = state.end {
                state.delivered = true
                return .end(end)
            }
            return .wait
        }
    }

    /// The caller left: by cancelling, or by dropping the stream.
    ///
    /// One that read the end did not leave.
    fileprivate func consumerLeft() {
        struct Waiting {
            var reader: CheckedContinuation<Void, Never>?
            var roomWaiters: [CheckedContinuation<Void, Never>] = []
            var left: (@Sendable () -> Void)?
        }
        let waiting: Waiting? = state.withLock { state in
            guard !state.gone, !state.delivered else { return nil }
            state.gone = true
            state.queued = []
            state.bytes = 0
            let waiting = Waiting(reader: state.reader, roomWaiters: state.roomWaiters, left: state.left)
            state.reader = nil
            state.roomWaiters = []
            state.left = nil
            return waiting
        }
        guard let waiting else { return }
        waiting.reader?.resume()
        for waiter in waiting.roomWaiters { waiter.resume() }
        waiting.left?()
    }

    private static func size(of event: ProcessEvent) -> Int {
        switch event {
        case .stdout(let bytes), .stderr(let bytes): bytes.count
        case .exited: 0
        }
    }
}

/// Tells its output that the caller left once the caller's stream lets it go.
private final class Departure: Sendable {
    let output: ProcessOutput

    init(output: ProcessOutput) {
        self.output = output
    }

    deinit {
        output.consumerLeft()
    }
}
