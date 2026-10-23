import Foundation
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

    @Test("Launch Services opens a holder's app bundle, never a bare executable or an unknown one")
    func bundleToOpen() {
        let app = URL(filePath: "/Applications/Drakkar.app", directoryHint: .isDirectory)
        #expect(LaunchHandover.bundleToOpen(holderBundle: app) == app)
        let debug = URL(filePath: "/Users/me/drakkar/.build/debug", directoryHint: .isDirectory)
        #expect(LaunchHandover.bundleToOpen(holderBundle: debug) == nil)
        #expect(LaunchHandover.bundleToOpen(holderBundle: nil) == nil)
    }
}
