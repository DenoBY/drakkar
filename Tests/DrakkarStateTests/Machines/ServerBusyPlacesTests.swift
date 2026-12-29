import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Questions about the agents at work on a server", .hangGuard)
struct ServerBusyPlacesTests {
    private struct Working {
        let harness: Harness
        let project: ProjectStore
        let title: String
    }

    private func working(
        on server: PlaceStoresTests.Server,
        isSpokenTo: Bool,
        isReached: Bool = true
    ) async throws -> Working {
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
        pane.hasTranscript = isSpokenTo
        pane.status = .working
        if !isReached { harness.store.machines.noteUnreached(server.name) }
        return Working(harness: harness, project: project, title: "\(project.project.name) · \(server.name)")
    }

    @Test(
        "Closing the project asks about its server's agent, which it stops; quitting does not, as it goes on",
        arguments: [true, false]
    )
    func serverAgent(isReached: Bool) async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let working = try await working(on: server, isSpokenTo: true, isReached: isReached)
        let store = working.harness.store

        let asked = store.busyPlaces(in: working.project)
        #expect(asked.map(\.project) == [working.title])
        #expect(asked.map(\.agents) == [1])
        #expect(store.busyPlaces.isEmpty)
        #expect(!store.shouldConfirmQuit)
        await server.client.disconnect()
    }

    @Test(
        "Quitting asks about a server's agent that has no session to show again, and ends it",
        arguments: [true, false]
    )
    func serverAgentWithNothingToShowAgain(isReached: Bool) async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let log = HostCallLog()
        server.log = log
        let working = try await working(on: server, isSpokenTo: false, isReached: isReached)
        let store = working.harness.store

        #expect(store.busyPlaces.map(\.project) == [working.title])
        #expect(store.shouldConfirmQuit)
        await store.serverAgents.endServerShells()
        #expect(log.sent.contains { $0.method == RPCMethod.terminalClose.name })
        await server.client.disconnect()
    }
}
