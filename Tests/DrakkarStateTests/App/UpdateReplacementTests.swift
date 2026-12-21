import Testing

@testable import DrakkarState

@Suite("Update replacement")
struct UpdateReplacementTests {
    private func downloading() -> UpdateReplacement {
        var replacement = UpdateReplacement()
        replacement.begin()
        replacement.foundNewer()
        return replacement
    }

    @Test("It lets the installation go and cancels it at once, then the newer update's download ends the cancelling")
    func cancelsThenDownloads() {
        var replacement = UpdateReplacement()
        replacement.begin()
        #expect(replacement.isCancelling)
        let letGo = replacement.cycleEnded(.quietly)
        #expect(letGo == .check(after: .zero))
        let cancelled = replacement.cycleEnded(.quietly)
        #expect(cancelled == .check(after: .zero))
        #expect(replacement.isCancelling)
        replacement.foundNewer()
        #expect(!replacement.isCancelling)
        #expect(replacement.isUnderWay)
        replacement.end()
        #expect(!replacement.isUnderWay)
    }

    @Test("An installer slow to quit is asked with a pause, and after ten checks an hour later")
    func slowInstaller() {
        var replacement = UpdateReplacement()
        replacement.begin()
        let steps = (0..<11).map { _ in replacement.cycleEnded(.quietly) }
        #expect(steps[2..<10].allSatisfy { $0 == .check(after: .seconds(1)) })
        #expect(steps[10] == .tryLater)
        #expect(replacement.isCancelling)
        let next = replacement.cycleEnded(.quietly)
        #expect(next == .check(after: .zero))
    }

    @Test("Each download or check that was not sent is tried again later", arguments: [false, true])
    func notSent(whileCancelling: Bool) {
        var replacement = UpdateReplacement()
        replacement.begin()
        if !whileCancelling { replacement.foundNewer() }
        for _ in 0..<3 {
            let step = replacement.cycleEnded(.notSent)
            #expect(step == .tryLater)
            #expect(!replacement.isCancelling)
        }
    }

    @Test("Nothing newer, or a damaged update, leaves the next check to the daily one")
    func settled() {
        var replacement = downloading()
        let step = replacement.cycleEnded(.settled)
        #expect(step == .nothing)
        #expect(!replacement.isUnderWay)
        let later = replacement.cycleEnded(.notSent)
        #expect(later == .nothing)
    }

    @Test(
        "Without a replacement a cycle's end asks nothing",
        arguments: [UpdateReplacement.End.quietly, .settled, .notSent]
    )
    func noReplacement(end: UpdateReplacement.End) {
        var replacement = UpdateReplacement()
        replacement.foundNewer()
        let step = replacement.cycleEnded(end)
        #expect(step == .nothing)
        #expect(!replacement.isUnderWay)
    }
}
