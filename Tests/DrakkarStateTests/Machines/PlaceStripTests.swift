import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The project's one tab strip: the tabs of this Mac's place and of its servers' places side by side, a tab of any of
/// them shown by showing its place.
@MainActor
@Suite(.hangGuard)
struct PlaceStripTests {
    @Test func aProjectOnThisMacAloneHasItsOwnTabsInItsStrip() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix-reattach"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let shell = project.tabState.newTab(.shell)
        let workspaceTab = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        let second = project.tabState.newTab(.shell)

        #expect(ids(project.strip.tabs.map(\.tab)) == ids(project.openTabs))
        #expect(ids(project.strip.tabs.map(\.tab)) == ids([shell, second, workspaceTab]))
        #expect(project.strip.tabs.allSatisfy { $0.store === project })

        project.activate(try #require(project.strip.tabs.first))
        #expect(project.activeTab === shell)
        #expect(project.places.shown == nil)
    }

    @Test func theStripLinesUpTheTabsOfEveryPlaceAsTheSidebarListsTheirCopies() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(repository: FakeRepository(workspaces: ["fix-reattach"]), servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let fix = try #require(project.workspaces.first { $0.folderName == "fix-reattach" })
        let ring = try #require(place.workspaces.first { $0.folderName == "ring-buffer" })

        let ringTab = place.tabState.addTab(in: ring.path, kind: .shell, start: nil)
        let fixTab = project.tabState.addTab(in: fix.path, kind: .shell, start: nil)
        let placeMain = place.tabState.newTab(.shell)
        let macMain = project.tabState.newTab(.shell)

        // YOUR BRANCH's tabs of each place, this Mac's first, then each place's workspaces' tabs.
        let order = ids([macMain, placeMain, fixTab, ringTab])
        #expect(ids(project.strip.tabs.map(\.tab)) == order)
        let stores = [project, place, project, place].map(ObjectIdentifier.init)
        #expect(project.strip.tabs.map { ObjectIdentifier($0.store) } == stores)
        // Every store of the project's tab lines them up alike.
        #expect(ids(place.strip.tabs.map(\.tab)) == order)
        await server.client.disconnect()
    }

    @Test func aTabOfAnotherPlaceShowsThatPlaceWithTheTabInFront() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        let macTab = project.tabState.newTab(.shell)
        let placeTab = place.tabState.newTab(.shell)
        _ = place.tabState.newTab(.shell)
        project.viewState.show(.sessions)

        project.activate(try #require(project.strip.tabs.first { $0.tab === placeTab }))
        #expect(project.shownStore === place)
        #expect(place.activeTab === placeTab)
        #expect(place.viewState.mode == .workspaces)
        // This Mac's place keeps its tab in front, for when it is shown again.
        #expect(project.activeTab === macTab)

        place.activate(try #require(place.strip.tabs.first { $0.tab === macTab }))
        #expect(project.shownStore === project)
        #expect(project.activeTab === macTab)
        #expect(place.activeTab === placeTab)
        await server.client.disconnect()
    }

    @Test func thePanelsOfTheProjectsTabStayAsTheyWereWhenAnotherPlaceIsShown() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        let macTab = project.tabState.newTab(.shell)
        let placeTab = place.tabState.newTab(.shell)
        // The Git log needs a repository read.
        #expect(await eventually { project.repository.hasRepositories && place.repository.hasRepositories })

        project.activate(try #require(project.strip.tabs.first { $0.tab === placeTab }))
        place.viewState.toggleFilesPanel()
        place.viewState.toggleGitLog()
        place.viewState.toggleSidebar()
        project.activate(try #require(project.strip.tabs.first { $0.tab === macTab }))
        #expect(project.shownStore === project)
        #expect(project.viewState.isFilesPanelShown)
        #expect(project.viewState.isGitLogOpen)
        #expect(project.viewState.isSidebarHidden)

        project.viewState.toggleFilesPanel()
        project.viewState.toggleGitLog()
        project.viewState.toggleSidebar()
        project.activate(try #require(project.strip.tabs.first { $0.tab === placeTab }))
        #expect(project.shownStore === place)
        #expect(!place.viewState.isFilesPanelShown)
        #expect(!place.viewState.isGitLogOpen)
        #expect(!place.viewState.isSidebarHidden)
        await server.client.disconnect()
    }

    @Test func changesAndAskStayWhenAnotherPlaceIsShown() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { project.repository.hasRepositories && place.repository.hasRepositories })

        place.viewState.showChangesPanel()
        place.viewState.isAskPanelShown = true
        #expect(project.viewState.isChangesPanelShown && project.viewState.isAskPanelShown)
        project.viewState.toggleChangesPanel()
        #expect(!place.viewState.isChangesPanelShown && place.viewState.isAskPanelShown)
        await server.client.disconnect()
    }

    @Test func theStripHasOnePreviewTabWhicheverPlaceAFileOpensIn() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        let kept = project.tabState.openCommitFile(
            CommitFileTab(hash: "a41c9e2f00", path: "kept.py", subject: "Ring buffer"),
            keeps: true
        )
        let macPreview = project.tabState.openCommitFile(
            CommitFileTab(hash: "a41c9e2f00", path: "session.py", subject: "Ring buffer")
        )
        #expect(ids(project.strip.tabs.map(\.tab)) == ids([kept, macPreview]))

        let placePreview = place.tabState.openCommitFile(
            CommitFileTab(hash: "9b4f310e00", path: "README.md", subject: "Merge")
        )
        #expect(placePreview.isPreview)
        #expect(ids(project.strip.tabs.map(\.tab)) == ids([kept, placePreview]))
        await server.client.disconnect()
    }

    @Test func aTabMovesAmongTheTabsOfItsCopyInItsOwnPlace() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        let macFirst = project.tabState.newTab(.shell)
        let macSecond = project.tabState.newTab(.shell)
        let placeFirst = place.tabState.newTab(.shell)
        let placeSecond = place.tabState.newTab(.shell)
        let strip = project.strip
        #expect(ids(strip.tabs.map(\.tab)) == ids([macFirst, macSecond, placeFirst, placeSecond]))

        // The server's main checkout's tabs, not this Mac's beside them.
        #expect(strip.span(of: placeSecond) == 2...3)
        #expect(strip.span(of: macFirst) == 0...1)
        strip.move(placeSecond, to: 0)
        #expect(ids(place.openTabs) == ids([placeSecond, placeFirst]))
        #expect(ids(project.openTabs) == ids([macFirst, macSecond]))
        #expect(ids(project.strip.tabs.map(\.tab)) == ids([macFirst, macSecond, placeSecond, placeFirst]))
        await server.client.disconnect()
    }

    @Test func closeOtherTabsClosesTheTabsOfEveryPlace() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        let kept = place.tabState.newTab(.shell)
        _ = place.tabState.newTab(.shell)
        _ = project.tabState.newTab(.shell)
        _ = project.tabState.newTab(.shell)

        place.tabState.closeOtherTabs(than: kept)
        #expect(ids(project.strip.tabs.map(\.tab)) == ids([kept]))
        #expect(project.openTabs.isEmpty)
        #expect(place.dialog == nil)
        await server.client.disconnect()
    }

    @Test func theProjectTabRingsWhatTheAgentsOfAnyPlaceDidUnseen() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        let tab = place.tabState.newTab(.shell)
        let pane = try #require(tab.orderedPanes.first)
        #expect(project.stripUnseenEvent == nil)
        // The Workspaces item and the project tab count the tabs of every place: the server's alone gives the dot.
        #expect(project.tabs.isEmpty)
        #expect(project.stripStatus == tab.status)
        #expect(place.stripStatus == tab.status)
        place.noteUnseen(.done, of: tab, from: pane)
        #expect(project.stripUnseenEvent == .done)
        #expect(place.stripUnseenEvent == .done)
        #expect(project.unseenEvent == nil)
        await server.client.disconnect()
    }

    @Test func theLayoutKeepsThePlaceOnShowAndBringsItBack() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        #expect(project.layout().shownPlace == nil)
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        project.showPlace(place)
        let saved = project.layout()
        #expect(saved.shownPlace == place.place.hostId.rawValue)

        // The next launch: the place comes back on show once its store is made.
        project.showPlace(project)
        project.restore(saved)
        #expect(project.shownStore === place)
        // A place the user picks since wins over the one waiting.
        project.showPlace(project)
        project.places.toShow = place.place.hostId
        project.showPlace(project)
        #expect(project.places.toShow == nil)
        await server.client.disconnect()
    }

    private func ids(_ tabs: [TabModel]) -> [UUID] {
        tabs.map(\.id)
    }
}
