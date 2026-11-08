import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@Suite(.hangGuard)
struct MachineStoreTests {
    @Test func thisMacConnectsToItsHost() async throws {
        let host = LocalHost.inProcess()
        let machines = MachineStore(thisMac: host)
        #expect(machines.thisMac.id == host.hostId)
        machines.start()
        #expect(await eventually { machines.thisMac.status == .online })
        let state = await machines.thisMac.client.state
        guard case .connected(let result, _) = state else {
            Issue.record("not connected: \(state)")
            return
        }
        #expect(result.hostId == host.hostId)
        #expect(result.build == host.build)
    }

    @Test func stopDisconnectsThisMac() async throws {
        let machines = MachineStore(thisMac: .inProcess())
        machines.start()
        #expect(await eventually { machines.thisMac.status == .online })
        await machines.stop()
        #expect(machines.thisMac.status == .offline)
    }

    @Test func projectIsPlacedOnThisMacAtItsRoot() async throws {
        let harness = Harness()
        let project = await harness.open()
        #expect(project.place == ProjectPlace(hostId: harness.store.machines.thisMac.id, path: harness.root))
        #expect(await eventually { harness.store.machines.thisMac.status == .online })
    }
}
