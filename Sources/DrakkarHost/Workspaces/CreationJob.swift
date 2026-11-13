import DrakkarProtocol
import Synchronization

/// The lines a creation of workspaces tells while it runs, kept for whoever follows it: the creation runs once,
/// whatever becomes of its answer, and a repeat of the call after a reconnect follows the same run.
///
/// A follower gets the lines kept so far, then those that come: each line that is kept, the latest progress only,
/// and the outcome last.
final class CreationJob<Line: Encodable & Sendable>: Sendable {
    private struct State {
        var kept: [Line] = []
        var latest: Line?
        /// Counts the progress lines, so a follower knows the one it has from a newer one.
        var latestNumber = 0
        var outcome: Line?
        var waiting: [CheckedContinuation<Void, Never>] = []

        mutating func takeWaiting() -> [CheckedContinuation<Void, Never>] {
            defer { waiting = [] }
            return waiting
        }

        /// The lines after `position`, which it moves past them; `nil` when there are none yet.
        func update(after position: inout Position) -> (lines: [Line], isOver: Bool)? {
            var lines = Array(kept[position.kept...])
            if outcome == nil, let latest, latestNumber > position.latestNumber { lines.append(latest) }
            if let outcome { lines.append(outcome) }
            guard !lines.isEmpty else { return nil }
            position = Position(kept: kept.count, latestNumber: latestNumber)
            return (lines, outcome != nil)
        }
    }

    /// Where a follower is.
    private struct Position {
        var kept = 0
        var latestNumber = 0
    }

    private let state = Mutex(State())

    /// Keeps a line every follower gets, such as the worktree's being added.
    func keep(_ line: Line) {
        wake(
            state.withLock { state in
                state.kept.append(line)
                return state.takeWaiting()
            }
        )
    }

    /// Puts `line` in the place of the progress told before.
    func progress(_ line: Line) {
        wake(
            state.withLock { state in
                state.latest = line
                state.latestNumber += 1
                return state.takeWaiting()
            }
        )
    }

    /// Ends the creation with its outcome.
    func end(with line: Line) {
        wake(
            state.withLock { state in
                state.outcome = line
                return state.takeWaiting()
            }
        )
    }

    /// Writes the creation's lines on `stream`, a JSON value a line, until its outcome, then ends the stream.
    func follow(into stream: LiveStream) async {
        var position = Position()
        let encoder = RPCCoding.encoder
        while let (lines, isOver) = await next(after: &position) {
            for line in lines {
                guard let encoded = try? encoder.encode(line) else {
                    // A line that does not encode would leave the client waiting for the outcome on an open stream.
                    stream.finish()
                    return
                }
                do {
                    try await stream.write(Array(encoded) + [UInt8(ascii: "\n")])
                } catch {
                    return
                }
            }
            if isOver {
                stream.finish()
                return
            }
        }
    }

    /// Waits for lines the follower at `position` lacks and moves it past them.
    ///
    /// - Returns: The lines, `nil` once the follower is cancelled: its wait ends then, not at the next line.
    private func next(after position: inout Position) async -> (lines: [Line], isOver: Bool)? {
        while !Task.isCancelled {
            if let update = state.withLock({ $0.update(after: &position) }) { return update }
            let current = position
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let ready = state.withLock { state in
                        var probe = current
                        guard !Task.isCancelled, state.update(after: &probe) == nil else { return true }
                        state.waiting.append(continuation)
                        return false
                    }
                    if ready { continuation.resume() }
                }
            } onCancel: {
                // Every waiter wakes; the others find nothing new and wait again.
                wake(state.withLock { $0.takeWaiting() })
            }
        }
        return nil
    }

    private func wake(_ waiting: [CheckedContinuation<Void, Never>]) {
        for continuation in waiting { continuation.resume() }
    }
}
