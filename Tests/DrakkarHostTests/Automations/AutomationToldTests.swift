import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct AutomationToldTests {
    @Test func theWindowsNoteAndTheSchedulersCountAsTold() async throws {
        let machine = try await AutomationMoveTests.Machine.start()
        let first = UUID()
        let second = UUID()
        let versions = [first: "a", second: "b"]
        #expect(await machine.automations.told(versions, includingScheduler: true) == [])
        try await machine.automations.noteTold(first, hash: "a")
        #expect(await machine.automations.told(versions, includingScheduler: false) == [first])
        // What the scheduler told while no window was there counts only for the window's first look.
        try machine.places.changeNotices.update { $0[second] = "b" }
        #expect(await machine.automations.told(versions, includingScheduler: false) == [first])
        #expect(await machine.automations.told(versions, includingScheduler: true) == [first, second])
        await machine.client.disconnect()
    }
}
