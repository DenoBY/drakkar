import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A click on a sidebar row of another place: a row without tabs gets its menu over the place shown, and only a pick
/// that opens a tab there shows that place.
@MainActor
@Suite(.hangGuard)
struct PlaceRowMenuTests {
    private struct Fixture {
        let server: PlaceStoresTests.Server
        let project: ProjectStore
        let place: ProjectStore
        let macTab: TabModel
    }

    /// A project with a place on a server, this Mac's place shown with a tab in front.
    private func fixture() async throws -> Fixture {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { place.workspaceLayout != nil })
        let macTab = project.tabState.newTab(.shell)
        _ = project.tabState.newTab(.shell)
        project.tabState.activate(macTab)
        return Fixture(server: server, project: project, place: place, macTab: macTab)
    }

    @Test("A row of another place without tabs gets its menu, the place shown and its tab in front left as they are")
    func menuLeavesTheShownPlace() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let place = fixture.place

        #expect(place.tabState.clickRow(place.main) == .opensMenu)

        #expect(project.shownStore === project)
        #expect(project.activeTab === fixture.macTab)
        #expect(project.viewState.mode == .workspaces)
        #expect(place.tabs.isEmpty)
        await fixture.server.client.disconnect()
    }

    @Test("The tabs of a server's place come back without closing the panels of the project's tab")
    func restoredPlaceKeepsThePanels() async throws {
        let fixture = try await fixture()
        let view = fixture.project.viewState
        view.restoreRightPanels(["changes", "ask"])

        fixture.place.restore(ProjectLayout(root: fixture.place.project.root, workspaces: []))

        #expect(view.isChangesPanelShown)
        #expect(view.isAskPanelShown)
        await fixture.server.client.disconnect()
    }

    @Test("New tab of another place's row menu shows that place with the new tab in front")
    func newTabShowsThePlace() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let place = fixture.place
        #expect(place.tabState.clickRow(place.main) == .opensMenu)

        place.tabState.openNewTab(.claude, in: place.main)

        #expect(project.shownStore === place)
        #expect(place.viewState.mode == .workspaces)
        #expect(place.activeTab?.agentPane?.kind == .claude)
        // This Mac's place keeps its tab in front, for when it is shown again.
        #expect(project.activeTab === fixture.macTab)
        await fixture.server.client.disconnect()
    }

    @Test("A row of another place with a tab shows that place with the tab in front, and no menu")
    func rowWithTabShowsThePlace() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let place = fixture.place
        let placeTab = place.tabState.newTab(.shell)
        project.viewState.show(.sessions)

        #expect(place.tabState.clickRow(place.main) == .showedTab)

        #expect(project.shownStore === place)
        #expect(place.activeTab === placeTab)
        #expect(place.viewState.mode == .workspaces)
        #expect(project.activeTab === fixture.macTab)
        await fixture.server.client.disconnect()
    }
}
