import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Questions about the agents at work on a server", .hangGuard)
struct ServerBusyPlacesTests {
    @Test("Closing the project asks about its server's agent, which it stops; quitting does not, as it goes on")
    func serverAgent() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        #expect(await eventually { !project.places.stores.isEmpty })
        let place = try #require(project.places.stores.first)
        let pane = try #require(place.tabState.newTab(.claude).agentPane)
        #expect(await eventually { !pane.isStarting || pane.launch.failure != nil })
        pane.launch.failure = nil
        pane.serverSession = ServerSession(id: TerminalSessionID(rawValue: "s-1"), client: server.client)
        pane.sessionID = UUID().uuidString
        pane.hasTranscript = true
        pane.status = .working

        let asked = harness.store.busyPlaces(in: project)
        #expect(asked.map(\.project) == ["\(project.project.name) · \(server.name)"])
        #expect(asked.map(\.agents) == [1])
        #expect(harness.store.busyPlaces.isEmpty)
        #expect(!harness.store.shouldConfirmQuit)
        await server.client.disconnect()
    }
}
