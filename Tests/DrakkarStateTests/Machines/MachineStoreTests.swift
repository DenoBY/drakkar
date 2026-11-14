import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

@Suite(.hangGuard)
struct MachineStoreTests {
    func isConnected(_ machines: MachineStore) async -> Bool {
        if case .connected(_, .compatible) = await machines.thisMac.client.state { return true }
        return false
    }

    @Test func thisMacConnectsToItsHost() async throws {
        let host = LocalHost.inProcess()
        let machines = MachineStore(thisMac: host)
        #expect(machines.thisMac.id == host.hostId)
        machines.start()
        #expect(await eventually { await isConnected(machines) })
        let state = await machines.thisMac.client.state
        guard case .connected(let result, _) = state else {
            Issue.record("not connected: \(state)")
            return
        }
        #expect(result.hostId == host.hostId)
        #expect(result.build == host.build)
        await machines.stop()
    }

    @Test func stopDisconnectsThisMac() async throws {
        let machines = MachineStore(thisMac: .inProcess())
        machines.start()
        #expect(await eventually { await isConnected(machines) })
        await machines.stop()
        #expect(await machines.thisMac.client.state == .disconnected)
    }

    @Test func storeNobodyHoldsLetsItsClientGo() async throws {
        weak var client: HostClient?
        do {
            let machines = MachineStore(thisMac: .inProcess())
            machines.start()
            client = machines.thisMac.client
            #expect(await eventually { await isConnected(machines) })
        }
        // The client closes its connection when it goes.
        #expect(await eventually { client == nil })
    }

    @Test func thisMacConnectsAgainWhenItsConnectionEnds() async throws {
        let host = LocalHost.inProcess()
        let transports = Mutex<[any HostTransport]>([])
        let recorded = LocalHost(hostId: host.hostId, build: host.build) {
            let transport = await host.connect()
            transports.withLock { $0.append(transport) }
            return transport
        }
        let machines = MachineStore(thisMac: recorded)
        machines.start()
        #expect(await eventually { await isConnected(machines) })
        let first = try #require(transports.withLock { $0.first })
        await first.close()
        #expect(await eventually { transports.withLock { $0.count } == 2 })
        #expect(await eventually { await isConnected(machines) })
        await machines.stop()
    }

    @Test func thisMacsConnectionDoesNotPing() async throws {
        let machines = MachineStore(thisMac: .inProcess())
        machines.start()
        #expect(await eventually { await isConnected(machines) })
        try await Task.sleep(for: .milliseconds(100))
        #expect(await machines.thisMac.client.minRTT() == nil)
        await machines.stop()
    }

    @Test func projectIsPlacedOnThisMacAtItsRoot() async throws {
        let harness = Harness()
        let project = await harness.open()
        #expect(project.place == ProjectPlace(hostId: harness.store.machines.thisMac.id, path: harness.root))
        #expect(await eventually { await isConnected(harness.store.machines) })
    }
}
