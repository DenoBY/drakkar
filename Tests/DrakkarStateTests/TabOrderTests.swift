import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Tab order")
struct TabOrderTests {
    @Test("Moving a tab right or left puts it at that strip position")
    func moveWithinMain() async {
        let project = await Harness().open()
        let first = project.newTab(.shell)
        let second = project.newTab(.shell)
        let third = project.newTab(.claude)
        project.moveTab(first, to: 2)
        #expect(project.openTabs.map(\.id) == [second.id, third.id, first.id])
        project.moveTab(third, to: 0)
        #expect(project.openTabs.map(\.id) == [third.id, second.id, first.id])
    }

    @Test("A tab stays within its copy's group: past the main tabs it stops at their end")
    func moveClampedToGroup() async {
        let project = await Harness(repository: FakeRepository(workspaces: ["ws-1"])).open()
        let first = project.newTab(.shell)
        let second = project.newTab(.shell)
        project.open(project.workspaces[0])
        let workspaceTab = project.openTabs[2]
        #expect(project.stripSpan(of: first) == 0...1)
        #expect(project.stripSpan(of: workspaceTab) == 2...2)
        project.moveTab(first, to: 2)
        #expect(project.openTabs.map(\.id) == [second.id, first.id, workspaceTab.id])
        project.moveTab(workspaceTab, to: 0)
        #expect(project.openTabs.last === workspaceTab)
    }

    @Test("A tab in the background keeps its place among the moved ones")
    func backgroundTabKeepsPlace() async {
        let project = await Harness().open()
        let first = project.newTab(.shell)
        let hidden = project.newTab(.shell)
        let third = project.newTab(.shell)
        hidden.setOpen(false)
        project.moveTab(third, to: 0)
        #expect(project.openTabs.map(\.id) == [third.id, first.id])
        #expect(project.mainTabs.map(\.id) == [third.id, first.id, hidden.id])
    }

    @Test("The moved order survives a restart")
    func orderPersists() async throws {
        let harness = Harness()
        let project = await harness.open()
        for title in ["a", "b", "c"] { project.rename(project.newTab(.shell), to: title) }
        project.moveTab(project.openTabs[0], to: 2)
        let state = harness.store.snapshot()

        let again = Harness()
        again.appState.saved.withLock { value in
            var moved = state
            moved.windows[0].projects[0].root = again.root
            moved.windows[0].projects[0].workspaces[0].path = again.root
            value = moved
        }
        await again.store.start(launchDirectory: nil)
        let restored = try #require(again.store.projects.first)
        #expect(restored.openTabs.map(\.customTitle) == ["b", "c", "a"])
    }
}
