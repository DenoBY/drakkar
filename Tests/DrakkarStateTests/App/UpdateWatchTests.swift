import DrakkarCore
import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarState

@MainActor
@Suite("Update watch", .hangGuard)
struct UpdateWatchTests {
    private static let waiting = UpdateOffer(version: "0.2.0", notes: ReleaseNotes(groups: []))
    private static let newer = UpdateOffer(version: "0.3.0", notes: ReleaseNotes(groups: []))

    private final class Waits: Sendable {
        private let all = Mutex<[(duration: Duration, latch: Latch)]>([])

        var durations: [Duration] { all.withLock { $0.map(\.duration) } }

        func wait(_ duration: Duration) async {
            let latch = Latch()
            all.withLock { $0.append((duration, latch)) }
            await latch.wait()
        }

        func lapse(_ index: Int) {
            all.withLock { $0[index].latch }.open()
        }
    }

    @MainActor
    private final class Stand {
        let waits = Waits()
        var isNewerOut = false
        var looks: [String] = []
        var replaced: [String] = []
        var tries = 0
        private(set) lazy var watch = UpdateWatch(
            interval: { .seconds(86400) },
            isNewerOut: { [unowned self] offer in
                looks.append(offer.version)
                return isNewerOut
            },
            replace: { [unowned self] in replaced.append($0.version) },
            tryAgain: { [unowned self] in tries += 1 },
            wait: { [waits] in await waits.wait($0) }
        )

        init(automatic: Bool = true) {
            watch.setAutomatic(automatic)
        }
    }

    @Test("It looks once a day while an update waits, and leaves it when nothing newer is out")
    func looksDaily() async {
        let stand = Stand()
        stand.watch.waits(Self.waiting)
        for day in 0..<3 {
            #expect(await eventually { stand.waits.durations.count == day + 1 })
            stand.waits.lapse(day)
        }
        #expect(await eventually { stand.waits.durations.count == 4 })
        #expect(stand.waits.durations == Array(repeating: .seconds(86400), count: 4))
        #expect(stand.looks == ["0.2.0", "0.2.0", "0.2.0"])
        #expect(stand.replaced.isEmpty)
    }

    @Test("A newer version replaces the waiting one once, and the newer one is watched in turn")
    func replaces() async {
        let stand = Stand()
        stand.isNewerOut = true
        stand.watch.waits(Self.waiting)
        #expect(await eventually { stand.waits.durations.count == 1 })
        stand.waits.lapse(0)
        #expect(await eventually { stand.replaced == ["0.2.0"] })
        stand.isNewerOut = false
        stand.watch.waits(Self.newer)
        #expect(await eventually { stand.waits.durations.count == 2 })
        stand.waits.lapse(1)
        #expect(await eventually { stand.looks == ["0.2.0", "0.3.0"] })
        #expect(stand.replaced == ["0.2.0"])
    }

    @Test("The same update told ready again keeps the day under way")
    func sameUpdateAgain() async {
        let stand = Stand()
        stand.watch.waits(Self.waiting)
        #expect(await eventually { stand.waits.durations.count == 1 })
        stand.watch.waits(Self.waiting)
        stand.waits.lapse(0)
        #expect(await eventually { stand.waits.durations.count == 2 })
        #expect(stand.looks == ["0.2.0"])
    }

    @Test("With automatic updates off it neither looks nor tries again; turned on, it looks")
    func automaticOff() async {
        let stand = Stand(automatic: false)
        stand.watch.waits(Self.waiting)
        stand.watch.tryLater()
        stand.watch.setAutomatic(true)
        #expect(await eventually { stand.waits.durations == [.seconds(86400)] })
        stand.watch.setAutomatic(false)
        stand.waits.lapse(0)
        stand.watch.setAutomatic(true)
        #expect(await eventually { stand.waits.durations.count == 2 })
        #expect(stand.looks.isEmpty)
        #expect(stand.tries == 0)
    }

    @Test("While the user restarts into the update nothing replaces it; a refused restart looks on")
    func pausedByRestart() async {
        let stand = Stand()
        stand.isNewerOut = true
        stand.watch.waits(Self.waiting)
        #expect(await eventually { stand.waits.durations.count == 1 })
        stand.watch.pause()
        stand.waits.lapse(0)
        stand.watch.setAutomatic(false)
        stand.watch.setAutomatic(true)
        stand.watch.resume()
        #expect(await eventually { stand.waits.durations.count == 2 })
        #expect(stand.looks.isEmpty)
        stand.waits.lapse(1)
        #expect(await eventually { stand.replaced == ["0.2.0"] })
    }

    @Test("Another try comes in an hour, one at a time")
    func triesInAnHour() async {
        let stand = Stand()
        stand.watch.tryLater()
        #expect(await eventually { stand.waits.durations == [.seconds(3600)] })
        stand.watch.tryLater()
        #expect(await eventually { stand.waits.durations.count == 2 })
        stand.waits.lapse(0)
        stand.waits.lapse(1)
        #expect(await eventually { stand.tries == 1 })
    }

    @Test("A newer version that is ready drops the timed try")
    func readyDropsTry() async {
        let stand = Stand()
        stand.watch.tryLater()
        #expect(await eventually { stand.waits.durations.count == 1 })
        stand.watch.waits(Self.newer)
        stand.waits.lapse(0)
        #expect(await eventually { stand.waits.durations.count == 2 })
        #expect(stand.tries == 0)
    }
}
