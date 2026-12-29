import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A clock the test moves by hand.
package final class HandClock: Sendable {
    private struct Sleeper {
        let until: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct State {
        var now: ContinuousClock.Instant
        var sleepers: [UUID: Sleeper] = [:]
    }

    private let state: Mutex<State>

    /// Creates the clock at `start`.
    package init(_ start: ContinuousClock.Instant = .now) {
        state = Mutex(State(now: start))
    }

    /// The clock's moment.
    package var now: ContinuousClock.Instant { state.withLock { $0.now } }

    /// Moves the clock on by `duration`.
    package func advance(by duration: Duration) {
        let due = state.withLock { state in
            state.now += duration
            let due = state.sleepers.filter { $0.value.until <= state.now }
            for id in due.keys { state.sleepers[id] = nil }
            return due.values.map(\.continuation)
        }
        for continuation in due { continuation.resume() }
    }

    package var sleeping: Int { state.withLock { $0.sleepers.count } }

    package func sleep(for duration: Duration) async throws {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let passes = state.withLock { state in
                    guard duration > .zero, !Task.isCancelled else { return true }
                    state.sleepers[id] = Sleeper(until: state.now + duration, continuation: continuation)
                    return false
                }
                if passes { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.continuation.resume()
        }
        try Task.checkCancellation()
    }
}

/// A wall clock the test moves by hand.
package final class HandDateClock: Sendable {
    private let moment: Mutex<Date>

    /// Creates the clock at `start`; by default ``wholeHourAhead``.
    package init(_ start: Date = HandDateClock.wholeHourAhead) {
        moment = Mutex(start)
    }

    /// A whole hour a day or so ahead of now: later than any moment a test writes by the wall clock, and on the hour,
    /// so schedules fire on the moments the test names.
    package static var wholeHourAhead: Date {
        let hour = 3600.0
        return Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / hour).rounded(.up) * hour + 86400)
    }

    /// The clock's moment.
    package var now: Date { moment.withLock { $0 } }

    /// Moves the clock on by `interval`.
    package func move(by interval: TimeInterval) {
        moment.withLock { $0 += interval }
    }

    /// Sets the clock to `date`.
    package func set(_ date: Date) {
        moment.withLock { $0 = date }
    }
}

/// Waits that lapse only when the test lapses them, such as the engine's for an agent's wake or for the clients'
/// answer before a Delete's folders go.
package final class HeldWaits: Sendable {
    private let waits = Mutex<[(duration: Duration, lapse: @Sendable () -> Void)]>([])

    package init() {}

    /// How many waits started.
    package var count: Int { waits.withLock { $0.count } }

    /// How long each wait that started was to take, in the order they started.
    package var durations: [Duration] { waits.withLock { $0.map(\.duration) } }

    /// Starts a wait of `duration` that runs `lapse` once the test lapses it.
    package func start(_ duration: Duration, lapse: @escaping @Sendable () -> Void) {
        waits.withLock { $0.append((duration, lapse)) }
    }

    /// Lapses the wait that started `index`-th, as if its time passed.
    package func lapse(_ index: Int) {
        waits.withLock { $0[index].lapse }()
    }
}
