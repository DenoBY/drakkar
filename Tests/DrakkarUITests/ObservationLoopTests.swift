import Observation
import Testing

@testable import DrakkarUI

@MainActor
@Observable
private final class Shelf {
    var title = "a"
}

/// What the renders saw.
@MainActor
private final class Log {
    var opened = false
    var renders = 0
    var seen: [String] = []
}

/// A render the loop did not start observes what it reads, and the pass it replaced starts nothing.
@MainActor
struct ObservationLoopTests {
    @Test func aRenderNowObservesWhatItReads() async {
        let shelf = Shelf()
        let log = Log()
        let loop = ObservationLoop {
            log.renders += 1
            if log.opened { log.seen.append(shelf.title) }
        }
        // Opened by a click: nothing the loop observes changed.
        log.opened = true
        loop.renderNow()
        shelf.title = "b"
        #expect(await eventually { log.seen == ["a", "b"] })
        #expect(log.renders == 3)
    }

    @Test func thePassARenderNowReplacedStartsNothing() async {
        let shelf = Shelf()
        let log = Log()
        let loop = ObservationLoop {
            log.renders += 1
            _ = shelf.title
        }
        loop.renderNow()
        shelf.title = "b"
        #expect(await eventually { log.renders == 3 })
        shelf.title = "c"
        #expect(await eventually { log.renders == 4 })
        // 1 at start, 1 now, then one per change: the replaced pass rendered nothing more.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(log.renders == 4)
    }

    /// Waits until `condition` holds: the loop's next pass starts on a later turn.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
