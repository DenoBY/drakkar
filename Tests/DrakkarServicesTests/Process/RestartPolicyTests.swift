import Testing

@testable import DrakkarServices

@Suite("Restarts of crashed child processes")
struct RestartPolicyTests {
    @Test("The pause doubles with each crash, and the fifth within three minutes gives up")
    func doublesThenGivesUp() {
        var crashes = RestartPolicy.Crashes<String>()
        let start = ContinuousClock.now
        let pauses = (0..<5).map { crashes.record("pyright", at: start + .seconds($0), firstPause: .seconds(1)) }
        #expect(pauses == [.seconds(1), .seconds(2), .seconds(4), .seconds(8), nil])
    }

    @Test("Crashes older than three minutes no longer count")
    func windowSlides() {
        var crashes = RestartPolicy.Crashes<String>()
        let start = ContinuousClock.now
        for minute in 0..<4 {
            _ = crashes.record("pyright", at: start + .seconds(minute * 60), firstPause: .seconds(1))
        }
        // The first crash is over three minutes old by now: four count, not five.
        #expect(crashes.record("pyright", at: start + .seconds(181), firstPause: .seconds(1)) == .seconds(8))
        #expect(crashes.record("pyright", at: start + .seconds(182), firstPause: .seconds(1)) == nil)
    }

    @Test("A reset forgets the crashes; other processes count on their own")
    func resetAndKeys() {
        var crashes = RestartPolicy.Crashes<String>()
        let now = ContinuousClock.now
        for _ in 0..<4 { _ = crashes.record("pyright", at: now, firstPause: .seconds(1)) }
        #expect(crashes.record("intelephense", at: now, firstPause: .seconds(1)) == .seconds(1))
        crashes.reset("pyright")
        #expect(crashes.record("pyright", at: now, firstPause: .seconds(1)) == .seconds(1))
    }
}
