import Testing

@testable import DrakkarServices

@Suite("A launch that finds its data folder held")
struct LaunchHandoverTests {
    @Test("A holder that took the folders and still runs comes forward")
    func delivered() {
        #expect(LaunchHandover.next(delivered: true, holderRunning: true, claimedFolder: false) == .bringForwardAndQuit)
    }

    @Test("A holder that quit or is unknown is never brought forward: Launch Services would start a new Drakkar")
    func holderGone() {
        #expect(LaunchHandover.next(delivered: true, holderRunning: false, claimedFolder: false) == .quit)
        #expect(LaunchHandover.next(delivered: false, holderRunning: false, claimedFolder: false) == .quit)
    }

    @Test("A request that did not go through quits while the folder stays held, even with the holder's app running")
    func undeliveredHeld() {
        #expect(LaunchHandover.next(delivered: false, holderRunning: true, claimedFolder: false) == .quit)
    }

    @Test("A request that did not go through starts here once this launch took the folder")
    func undeliveredFree() {
        #expect(LaunchHandover.next(delivered: false, holderRunning: false, claimedFolder: true) == .startHere)
        #expect(LaunchHandover.next(delivered: false, holderRunning: true, claimedFolder: true) == .startHere)
    }
}
