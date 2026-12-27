import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Models of an automation's agent", .hangGuard)
@MainActor
struct AutomationModelsTests {
    @Test("A row's models are those the program of its machine told; Drakkar's own list stands where none did")
    func modelsOfMachine() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let automations = fixture.automations
        let newer = [AgentModel(id: "fake-9", label: "Fake 9")]
        let server = try InboxMachinesTests.Server(
            base: fixture.base,
            agent: .claude.beside(FakeHostAdapter(toldModels: ToldAgentModels(models: newer)))
        )
        let client = try await server.client()
        let theirs = try await HostAutomations(client: client)
            .create(Automation(id: UUID(), name: "Disk watch"), prompt: "Look.")
        automations.syncServers(
            reached: [server.id: ("dev-1", client)],
            known: [server.id: "dev-1"],
            cached: [:]
        )
        let row = AutomationsStore.rowKey(theirs.slug, on: server.id)
        #expect(await eventually { automations.entry(slug: row) != nil })
        #expect(automations.models(of: .fake, forRow: row) == AgentKind.fake.models)
        for agent in [AgentKind.fake, .claude] { await automations.readModels(of: agent, forRow: row) }
        await automations.readModels(of: .fake, forRow: "mine")
        #expect(automations.models(of: .fake, forRow: row) == newer)
        #expect(automations.models(of: .fake, forRow: "mine") == AgentKind.fake.models)
        #expect(automations.models(of: .claude, forRow: row) == AgentKind.claude.models)
        await client.disconnect()
    }
}
