import DrakkarTestSupport
import Synchronization

nonisolated final class FakeUserInput: Sendable {
    private let passed = Mutex(Duration.zero)
    let next = Latch()

    var sinceLast: Duration {
        get { passed.withLock { $0 } }
        set { passed.withLock { $0 = newValue } }
    }
}

/// The instant this Mac's host checks shells for servers by: the real one until a test sets it.
nonisolated final class ProbeClock: Sendable {
    private let pinned = Mutex<ContinuousClock.Instant?>(nil)

    var now: ContinuousClock.Instant {
        get { pinned.withLock { $0 } ?? .now }
        set { pinned.withLock { $0 = newValue } }
    }

    /// Stops the clock at the real instant, for the test to move on.
    @discardableResult
    func stop() -> ProbeClock {
        now = .now
        return self
    }
}
