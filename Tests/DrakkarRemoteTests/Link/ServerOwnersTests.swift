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

    @Test(arguments: [true, false])
    func serverThatIsRemovedButKeepsItsHostForgetsTheDevices(renamed: Bool) async throws {
        let setup = try await ServerMachinesTests()
        await setup.host.tell(home: "/home/me")
        let saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        let (machines, store) = setup.machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { store.reached["dev-1"] != nil })
        let session = try #require(setup.seen.sessions.first)
        await session.print("{\"link\":\"0a\",\"relay\":\"0b\"}\n")
        _ = try await machines.trust("1a", on: "dev-1")
        if renamed { machines.perform(.rename("dev-1", to: "dev-2")) }
        let name = renamed ? "dev-2" : "dev-1"
        machines.perform(.remove(name, RemoveMachineChoice()))
        #expect(await eventually { store.servers.isEmpty })
        #expect(await session.runs.last?.command.line.hasSuffix("'devices' '--forget' '1a'") == true)
        #expect(machines.devicesOwners.isEmpty && machines.withdrawingDevices.isEmpty)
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
