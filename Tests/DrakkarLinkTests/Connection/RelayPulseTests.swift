import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarLink

@Suite(.hangGuard)
struct RelayPulseTests {
    private final class Line: Sendable {
        let pings = Atomic(0)
        let isSilent = Atomic(false)
        let answers = Mutex(true)
        let pulse = Mutex<RelayPulse?>(nil)

        init(_ timing: RelayPulse.Timing) {
            let pulse = RelayPulse(timing) { [weak self] in
                guard let self else { return }
                pings.add(1, ordering: .relaxed)
                if answers.withLock(\.self) { self.pulse.withLock(\.self)?.heard() }
            } silent: { [weak self] in
                self?.isSilent.store(true, ordering: .relaxed)
            }
            self.pulse.withLock { $0 = pulse }
        }

        var kept: RelayPulse? { pulse.withLock(\.self) }
        var pingCount: Int { pings.load(ordering: .relaxed) }
        var gaveUp: Bool { isSilent.load(ordering: .relaxed) }
    }

    @Test func pingsGoOnWhileTheyAreAnsweredAndEndWithSilence() async throws {
        let line = Line(RelayPulse.Timing(interval: .milliseconds(20), patience: .milliseconds(10)))
        let pulse = try #require(line.kept)
        pulse.start()
        #expect(await eventually { line.pingCount >= 5 })
        #expect(!line.gaveUp)
        line.answers.withLock { $0 = false }
        #expect(await eventually { line.gaveUp })
        let count = line.pingCount
        try await Task.sleep(for: .milliseconds(100))
        #expect(line.pingCount == count)
    }

    @Test func checkDoesNotWaitForTheTurn() async throws {
        let line = Line(RelayPulse.Timing(interval: .seconds(3600), patience: .milliseconds(10)))
        let pulse = try #require(line.kept)
        pulse.start()
        pulse.beatNow()
        #expect(await eventually { line.pingCount == 1 })
        line.answers.withLock { $0 = false }
        pulse.beatNow()
        #expect(await eventually { line.gaveUp })
        #expect(line.pingCount == 2)
    }

    @Test func stoppedPulsePingsNoMore() async throws {
        let line = Line(RelayPulse.Timing(interval: .milliseconds(20), patience: .milliseconds(10)))
        let pulse = try #require(line.kept)
        pulse.start()
        #expect(await eventually { line.pingCount >= 1 })
        pulse.stop()
        try await Task.sleep(for: .milliseconds(50))
        let count = line.pingCount
        try await Task.sleep(for: .milliseconds(100))
        #expect(line.pingCount == count && !line.gaveUp)
    }

    @Test func usualTimingIsTheOneTheRelayAsksFor() {
        let timing = RelayPulse.Timing()
        #expect(timing.interval == .seconds(30) && timing.patience == .seconds(10))
    }
}

struct RelayDialFailureTests {
    @Test(arguments: [
        ("60", Duration.seconds(60)), ("0", .zero), ("-5", .zero), ("99999999999999", .seconds(3600)),
    ])
    func retryAfterIsHeldWithinAnHour(header: String, wait: Duration) {
        let failure = RelayDialFailure.notUpgraded(status: 429, retryAfterHeader: header)
        #expect(failure.end == .notUpgraded(status: 429, retryAfter: wait))
    }

    @Test(arguments: [nil, "", "Wed, 21 Oct 2026 07:28:00 GMT", "99999999999999999999999"])
    func otherRetryAfterIsNone(header: String?) {
        let failure = RelayDialFailure.notUpgraded(status: 503, retryAfterHeader: header)
        #expect(failure.end == .notUpgraded(status: 503, retryAfter: nil))
    }

    @Test func addressIsTheRelays() {
        let room = RoomNumber(leading: Array(repeating: 0xab, count: 16))
        let number = String(repeating: "ab", count: 16)
        #expect(RelayAddress.drakkar.url(of: .pair(room)) == "wss://relay.drakkar.run:443/v1/pair/\(number)")
        #expect(RelayAddress.drakkar.url(of: .code(room)) == "wss://relay.drakkar.run:443/v1/code/\(number)")
    }
}
