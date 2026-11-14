import DrakkarState
import DrakkarTestSupport

nonisolated extension HandClock {
    /// The clock as notices read it: their own wake never comes, the test ticks or expires them instead.
    var clock: NoticeClock {
        NoticeClock(
            now: { [self] in now },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
    }
}
