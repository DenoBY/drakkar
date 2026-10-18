import Testing

@testable import DrakkarServices

@Suite("A launch that finds its data folder held")
struct LaunchHandoverTests {
    @Test("A holder that still runs comes forward, whether or not the request reached it")
    func holderRunning() {
        #expect(LaunchHandover.next(holderRunning: true, claimedFolder: false) == .bringForwardAndQuit)
    }

    @Test("A holder that quit or is unknown is never brought forward while the folder stays held")
    func holderGone() {
        #expect(LaunchHandover.next(holderRunning: false, claimedFolder: false) == .quit)
    }

    @Test("A launch that took the folder after the request did not go through starts here")
    func folderTaken() {
        #expect(LaunchHandover.next(holderRunning: false, claimedFolder: true) == .startHere)
        #expect(LaunchHandover.next(holderRunning: true, claimedFolder: true) == .startHere)
    }
}
