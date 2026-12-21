import DrakkarCore
import Testing

@testable import DrakkarState

@MainActor
@Suite("Update hold")
struct UpdateHoldTests {
    private static let offer = UpdateOffer(version: "0.2.0", notes: ReleaseNotes(groups: []))

    private final class Installs {
        var done = 0
    }

    private func held(_ installs: Installs) -> UpdateHold {
        var hold = UpdateHold()
        hold.hold(Self.offer) { installs.done += 1 }
        return hold
    }

    @Test("A held update answers a check as ready, and Restart now installs it")
    func held() throws {
        let installs = Installs()
        var hold = held(installs)
        #expect(hold.ready == Self.offer)
        let taken = hold.takeInstallation()
        let install = try #require(taken)
        install()
        #expect(installs.done == 1)
        #expect(hold.ready == nil)
        let again = hold.takeInstallation()
        #expect(again == nil)
        #expect(hold.installation != nil)
    }

    @Test("Once the held cycle ends, a check and Restart now go to the updater", arguments: [false, true])
    func cycleEnded(afterRestart: Bool) {
        let installs = Installs()
        var hold = held(installs)
        if afterRestart { _ = hold.takeInstallation() }
        let ended = hold.cycleEnded()
        #expect(ended == Self.offer)
        #expect(hold.ready == nil)
        #expect(hold.offer == nil)
        #expect(hold.installation == nil)
        let taken = hold.takeInstallation()
        #expect(taken == nil)
        #expect(installs.done == 0)
    }

    @Test("With nothing held, an end of a cycle changes nothing")
    func nothingHeld() {
        var hold = UpdateHold()
        let ended = hold.cycleEnded()
        #expect(ended == nil)
        #expect(hold.ready == nil)
        let taken = hold.takeInstallation()
        #expect(taken == nil)
    }
}
