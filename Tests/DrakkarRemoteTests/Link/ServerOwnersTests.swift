import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarMachineLink

@MainActor
@Suite(.hangGuard)
struct ServerOwnersTests {
    @Test func serverTellsItsKeysAmongWhatItsShellPrints() async throws {
        let setup = try await ServerMachinesTests()
        await setup.host.tell(home: "/home/me")
        let saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        let (machines, store) = setup.machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { store.reached["dev-1"] != nil })
        let session = try #require(setup.seen.sessions.first)
        await session.print("Welcome {}\n{\"link\":\"0a\",\"relay\":\"0b\"}\nbye\n")
        #expect(try await machines.trust("1a", on: "dev-1") == ServerDeviceKeys(link: "0a", relay: "0b"))
        try await machines.forget("2b", on: "dev-1")
        let lines = await session.runs.map(\.command.line)
        #expect(lines.contains { $0.hasSuffix("'100' 'devices' '--owner' '1a'") })
        #expect(lines.contains { $0.hasSuffix("'100' 'devices' '--forget' '2b'") })

        await session.print("Welcome\n")
        await #expect(throws: ServerOwnerFailure.self) { try await machines.trust("1a", on: "dev-1") }
        await session.setCommandStatus(1)
        await #expect(throws: ServerOwnerFailure(sentence: "sudo: 1 incorrect password")) {
            try await machines.trust("1a", on: "dev-1")
        }
        await #expect(throws: ServerOwnerFailure.self) { try await machines.forget("1a", on: "gone") }
        await store.stop()
    }

    enum Removal: CaseIterable, Sendable {
        case plain, renamedBefore, renamedMeanwhile, refused
    }

    @Test(arguments: Removal.allCases)
    func serverThatIsRemovedButKeepsItsHostForgetsTheDevices(_ removal: Removal) async throws {
        let setup = try await ServerMachinesTests()
        await setup.host.tell(home: "/home/me")
        let state = DevicesState(delivery: DeviceDelivery(owner: "1a"))
        try await setup.thisMac.answer(
            "events.subscribe",
            with: EventsSubscribeResult(
                hostId: HostID(rawValue: "server-1"),
                head: 1,
                snapshots: [TopicSnapshot(topic: .devices, payload: try JSONValue(encoding: state))],
                events: [],
                runId: setup.thisMac.runId
            )
        )
        let saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        let (machines, store) = setup.machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { store.reached["dev-1"] != nil })
        let session = try #require(setup.seen.sessions.first)
        func count(_ flag: String) async -> Int {
            await session.runs.count { $0.command.line.hasSuffix("'devices' '\(flag)' '1a'") }
        }
        let runner = try #require(machines.serverDevices)
        runner.start()
        #expect(await eventually { await count("--owner") == 1 })
        let gate = Latch(isOpen: removal != .renamedMeanwhile)
        await session.holdForget(until: gate)
        if removal == .refused { await session.setCommandStatus(1) }
        if removal == .renamedBefore { machines.perform(.rename("dev-1", to: "dev-2")) }
        machines.perform(.remove(removal == .renamedBefore ? "dev-2" : "dev-1", RemoveMachineChoice()))
        #expect(await eventually { await count("--forget") == 1 })
        if removal == .renamedMeanwhile { machines.perform(.rename("dev-1", to: "dev-2")) }
        gate.open()
        #expect(await eventually { store.servers.isEmpty && machines.sessions.isEmpty })
        #expect(await count("--forget") == 1)
        runner.stop()
        await store.stop()
    }

    @Test func serverWithoutDevicesIsRemovedWithoutAWord() async throws {
        let setup = try await ServerMachinesTests()
        await setup.host.tell(home: "/home/me")
        let saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        let (machines, store) = setup.machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { store.reached["dev-1"] != nil })
        let session = try #require(setup.seen.sessions.first)
        machines.perform(.remove("dev-1", RemoveMachineChoice()))
        #expect(await eventually { store.servers.isEmpty })
        #expect(await !session.runs.contains { $0.command.line.contains("'devices'") })
        await store.stop()
    }
}
