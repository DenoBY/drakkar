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
        await settle()
        #expect(log.seen == ["a", "b"])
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
        await settle()
        shelf.title = "c"
        await settle()
        // 1 at start, 1 now, then one per change.
        #expect(log.renders == 4)
    }

    /// Lets the loop's next pass, started on a later turn, run.
    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }
}
