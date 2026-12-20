import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A server's place in its project's window: found through its project's tab, though the window lists only the tab,
/// and its Workspace settings read and kept on its server.
@MainActor
@Suite(.hangGuard)
struct PlaceWindowTests {
    @Test func aServersPlaceIsHeldByTheWindowOfItsProjectsTab() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        let window = try #require(harness.store.appWindows.window(of: project))
        let other = WindowModel()

        #expect(!window.projects.contains { $0 === place })
        #expect(WindowModel.holding(place, among: [other, window]) === window)
        #expect(WindowModel.holding(project, among: [other, window]) === window)
        #expect(WindowModel.holding(place, among: [other]) == nil)
        await server.client.disconnect()
    }

    @Test func workspaceSettingsOfAServersPlaceAreKeptOnItsServer() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        server.keepsPreferences = true
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { place.places.isLive })
        await harness.store.preferences.readPlacePreferences(of: place)

        let shown = place.settings.snapshot()
        #expect(
            place.settings.saveWorkspaceSettings(setup: "make server", teardown: nil, copy: shown.copy, shown: shown)
        )

        #expect(place.settings.snapshot().setup == "make server")
        #expect(project.settings.snapshot().setup == nil)
        await harness.store.preferences.flushServerPreferences()
        let onServer = HostProjectPreferences(client: server.client, delay: .zero)
        #expect(await onServer.load()?.first?.setupCommand == "make server")
        await server.client.disconnect()
    }
}
