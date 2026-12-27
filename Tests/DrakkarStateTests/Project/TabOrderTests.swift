import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Tab order")
struct TabOrderTests {
    @Test("Moving a tab right or left puts it at that strip position")
    func moveWithinMain() async {
        let project = await Harness().open()
        let first = project.tabState.newTab(.shell)
        let second = project.tabState.newTab(.shell)
        let third = project.tabState.newTab(.claude)
        project.tabState.moveTab(first, to: 2)
        #expect(project.openTabs.map(\.id) == [second.id, third.id, first.id])
        project.tabState.moveTab(third, to: 0)
        #expect(project.openTabs.map(\.id) == [third.id, second.id, first.id])
    }

    @Test("A tab stays within its copy's group: past the main tabs it stops at their end")
    func moveClampedToGroup() async {
        let project = await Harness(repository: FakeRepository(workspaces: ["ws-1"])).open()
        let first = project.tabState.newTab(.shell)
        let second = project.tabState.newTab(.shell)
        project.tabState.open(project.workspaces[0])
        let workspaceTab = project.openTabs[2]
        #expect(project.tabState.stripSpan(of: first) == 0...1)
        #expect(project.tabState.stripSpan(of: workspaceTab) == 2...2)
        project.tabState.moveTab(first, to: 2)
        #expect(project.openTabs.map(\.id) == [second.id, first.id, workspaceTab.id])
        project.tabState.moveTab(workspaceTab, to: 0)
        #expect(project.openTabs.last === workspaceTab)
    }

    @Test("A closed tab gives way to the one its workspace showed before it, not to the next workspace's")
    func closedTabStaysInItsWorkspace() async {
        let project = await Harness(repository: FakeRepository(workspaces: ["ws-1", "ws-2"])).open()
        let tabs = project.tabState
        let main = tabs.newTab(.shell)
        tabs.open(project.workspaces[0])
        let agent = project.activeTab
        tabs.open(project.workspaces[1])
        tabs.activate(main)
        let content = CustomTabContent(kind: "commit-diff", key: "k", title: "a.py")
        let diff = tabs.showDiff(content, in: project.workspaces[0])
        tabs.close(diff, answer: .stop)
        #expect(project.activeTab === agent)

        agent.map { tabs.close($0, answer: .stop) }
        #expect(project.activeTab === main)
    }

    @Test("A tab in the background keeps its place among the moved ones")
    func backgroundTabKeepsPlace() async {
        let project = await Harness().open()
        let first = project.tabState.newTab(.shell)
        let hidden = project.tabState.newTab(.shell)
        let third = project.tabState.newTab(.shell)
        hidden.setOpen(false)
        project.tabState.moveTab(third, to: 0)
        #expect(project.openTabs.map(\.id) == [third.id, first.id])
        #expect(project.mainTabs.map(\.id) == [third.id, first.id, hidden.id])
    }

    @Test("⇧⌘T puts a closed tab back between the tabs it was between, in front")
    func reopenInPlace() async throws {
        let project = await Harness().open()
        let (first, middle, last) = (
            project.tabState.newTab(.shell), project.tabState.newTab(.shell), project.tabState.newTab(.shell)
        )
        project.tabState.rename(middle, to: "notes")
        project.tabState.close(middle, answer: .stop)
        project.tabState.newTab(.shell)
        project.tabState.reopenClosedTab()
        let reopened = try #require(project.activeTab)
        #expect(project.openTabs.map(\.customTitle) == [nil, "notes", nil, nil])
        #expect(project.openTabs.prefix(3).map(\.id) == [first.id, reopened.id, last.id])
        #expect(reopened.workspacePath == project.main.path)
    }

    @Test("Tabs closed one after another come back in their old order")
    func reopenSeveralInPlace() async {
        let project = await Harness().open()
        for title in ["a", "b", "c", "d"] { project.tabState.rename(project.tabState.newTab(.shell), to: title) }
        project.tabState.close(project.openTabs[1], answer: .stop)
        project.tabState.close(project.openTabs[1], answer: .stop)
        #expect(project.openTabs.map(\.customTitle) == ["a", "d"])
        project.tabState.reopenClosedTab()
        project.tabState.reopenClosedTab()
        #expect(project.openTabs.map(\.customTitle) == ["a", "b", "c", "d"])
    }

    @Test("Its left neighbour closed since, the tab goes before the one on its right")
    func reopenBeforeRight() async {
        let project = await Harness().open()
        for title in ["a", "b", "c", "d"] { project.tabState.rename(project.tabState.newTab(.shell), to: title) }
        project.tabState.close(project.openTabs[2], answer: .stop)
        project.tabState.removeTab(project.openTabs[1])
        project.tabState.reopenClosedTab()
        #expect(project.openTabs.map(\.customTitle) == ["a", "c", "d"])
    }

    @Test("Both neighbours gone, the tab goes to its old index, or to the end when fewer tabs are left")
    func reopenAtIndex() async {
        let project = await Harness().open()
        for title in ["a", "b", "c", "d"] { project.tabState.rename(project.tabState.newTab(.shell), to: title) }
        project.tabState.close(project.openTabs[2], answer: .stop)
        for tab in project.openTabs where tab.customTitle != "a" { project.tabState.removeTab(tab) }
        project.tabState.rename(project.tabState.newTab(.shell), to: "e")
        project.tabState.rename(project.tabState.newTab(.shell), to: "f")
        project.tabState.reopenClosedTab()
        #expect(project.openTabs.map(\.customTitle) == ["a", "e", "c", "f"])

        project.tabState.close(project.openTabs[3], answer: .stop)
        for tab in project.openTabs.dropFirst() { project.tabState.removeTab(tab) }
        project.tabState.reopenClosedTab()
        #expect(project.openTabs.map(\.customTitle) == ["a", "f"])
    }

    @Test("A moved left neighbour takes the reopened tab along; a workspace's tabs stay apart")
    func reopenAfterMovedLeft() async throws {
        let project = await Harness(repository: FakeRepository(workspaces: ["ws-1"])).open()
        project.tabState.rename(project.tabState.newTab(.shell), to: "a")
        project.tabState.open(project.workspaces[0])
        let workspaceTab = try #require(project.tabs.first { $0.workspacePath != project.main.path })
        for title in ["b", "c"] { project.tabState.rename(project.tabState.newTab(.shell), to: title) }
        #expect(project.tabs.map(\.customTitle) == ["a", nil, "b", "c"])
        project.tabState.close(project.openTabs[1], answer: .stop)
        project.tabState.moveTab(project.openTabs[0], to: 1)
        project.tabState.reopenClosedTab()
        #expect(project.tabs.map(\.customTitle) == [nil, "c", "a", "b"])
        #expect(project.openTabs.map(\.customTitle) == ["c", "a", "b", nil])
        #expect(project.openTabs.last === workspaceTab)
    }

    @Test("A tab closed after one that came back finds it under its new id")
    func reopenAfterReopenedNeighbour() async {
        let project = await Harness().open()
        for title in ["a", "b", "c", "d"] { project.tabState.rename(project.tabState.newTab(.shell), to: title) }
        project.tabState.close(project.openTabs[2], answer: .stop)
        project.tabState.close(project.openTabs[1], answer: .stop)
        project.tabState.moveTab(project.openTabs[0], to: 1)
        #expect(project.openTabs.map(\.customTitle) == ["d", "a"])
        project.tabState.reopenClosedTab()
        #expect(project.openTabs.map(\.customTitle) == ["d", "a", "b"])
        project.tabState.reopenClosedTab()
        #expect(project.openTabs.map(\.customTitle) == ["d", "a", "b", "c"])
    }

    @Test("A neighbour running in the background keeps the reopened tab in its place among the open ones")
    func reopenNextToBackgroundTab() async {
        let project = await Harness().open()
        for title in ["a", "h", "c", "d"] { project.tabState.rename(project.tabState.newTab(.shell), to: title) }
        project.tabState.close(project.openTabs[1], answer: .keepRunning)
        project.tabState.close(project.openTabs[1], answer: .stop)
        #expect(project.openTabs.map(\.customTitle) == ["a", "d"])
        project.tabState.reopenClosedTab()
        #expect(project.mainTabs.map(\.customTitle) == ["a", "h", "c", "d"])
        #expect(project.openTabs.map(\.customTitle) == ["a", "c", "d"])
        #expect(project.mainTabs[1].isOpen == false)
    }

    @Test("The moved order survives a restart")
    func orderPersists() async throws {
        let harness = Harness()
        let project = await harness.open()
        for title in ["a", "b", "c"] { project.tabState.rename(project.tabState.newTab(.shell), to: title) }
        project.tabState.moveTab(project.openTabs[0], to: 2)
        let state = harness.store.stateKeeper.snapshot()

        let again = Harness()
        again.appState.saved.withLock { value in
            var moved = state
            moved.windows[0].projects[0].root = again.root
            moved.windows[0].projects[0].workspaces[0].path = again.root
            value = moved
        }
        await again.store.start(launchDirectory: nil)
        let restored = try #require(again.store.appWindows.projects.first)
        #expect(restored.openTabs.map(\.customTitle) == ["b", "c", "a"])
    }
}
