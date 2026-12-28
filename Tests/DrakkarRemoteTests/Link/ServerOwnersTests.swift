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
}
