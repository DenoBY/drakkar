import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Place of a new tab")
struct NewTabPlaceTests {
    private func opened(_ workspaces: [String] = ["ws-1"]) async -> (harness: Harness, project: ProjectStore) {
        let harness = Harness(repository: FakeRepository(workspaces: workspaces))
        return (harness, await harness.open())
    }

    @Test("In the main checkout while no tab is open or one of its tabs is in front")
    func mainCheckout() async {
        let (_, project) = await opened()
        #expect(project.tabState.copyForNewTab === project.main)
        project.tabState.newTab(.shell)
        #expect(project.tabState.copyForNewTab === project.main)
    }

    @Test("In the workspace of the tab in front, right after it")
    func workspaceOfActiveTab() async throws {
        let (_, project) = await opened()
        let main = project.tabState.newTab(.shell)
        let workspace = project.workspaces[0]
        project.tabState.newTab(.claude, in: workspace)
        let claude = try #require(project.activeTab)
        project.tabState.newTab(.shell, in: project.tabState.copyForNewTab)
        let last = try #require(project.activeTab)
        project.tabState.activate(claude)

        let copy = project.tabState.copyForNewTab
        #expect(copy === workspace)
        let new = try #require(project.tabState.newTab(.shell, in: copy))

        #expect(new.workspacePath == workspace.path)
        #expect(project.activeTab === new)
        #expect(project.openTabs.map(\.id) == [main.id, claude.id, new.id, last.id])
    }

    @Test("A file of a workspace in front: the new tab goes after the workspace's last terminal tab")
    func fileInFront() async throws {
        let (_, project) = await opened()
        let workspace = project.workspaces[0]
        let shell = try #require(project.tabState.newTab(.shell, in: workspace))
        let file = UUID()
        project.tabState.addFileTab(id: file, copy: workspace.path, title: "notes.md")
        project.tabState.activate(try #require(project.tab(id: file)))

        let new = try #require(project.tabState.newTab(.shell, in: project.tabState.copyForNewTab))

        #expect(project.openTabs.map(\.id) == [shell.id, new.id, file])
        #expect(new.workspacePath == workspace.path)
    }

    @Test("A tab of the main checkout opens right after the one in front, a workspace's in front leaves it at the end")
    func mainOrder() async throws {
        let (_, project) = await opened()
        let first = project.tabState.newTab(.shell)
        let second = project.tabState.newTab(.shell)
        project.tabState.activate(first)
        let next = project.tabState.newTab(.shell)
        #expect(project.openTabs.map(\.id) == [first.id, next.id, second.id])
        let own = try #require(project.tabState.newTab(.shell, in: project.workspaces[0]))
        let last = project.tabState.newTab(.shell)
        #expect(project.openTabs.map(\.id) == [first.id, next.id, second.id, last.id, own.id])
    }

    @Test("A workspace whose folder is gone gives way to the main checkout")
    func missingWorkspace() async {
        let (_, project) = await opened()
        project.tabState.newTab(.shell, in: project.workspaces[0])
        project.workspaces[0].markMissing()
        #expect(project.tabState.copyForNewTab === project.main)
    }

    @Test("A shell beside the workspace's agent leaves the agent the one the row starts again")
    func shellKeepsLastAgent() async {
        let (_, project) = await opened()
        let workspace = project.workspaces[0]
        project.tabState.newTab(.claude, in: workspace)
        project.tabState.newTab(.shell, in: workspace)
        #expect(workspace.lastAgent == .claude)
    }

    @Test("In a workspace of several repositories: its common folder, from a file of one of them too")
    func groupFolder() async throws {
        let disk = try await DiskWorkspaces(repositories: ["shop/api", "shop/web"])
        let root = await disk.open(disk.repo("shop"))
        await root.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "refunds",
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("shop/\($0)")) }
            )
        )
        let workspace = try #require(root.workspaces.first { $0.record.groupID != nil })
        let group = try #require(root.groups.workspaceGroup(of: workspace))
        let member = try #require(group.members.first).worktree
        let file = UUID()
        root.tabState.addFileTab(id: file, copy: member, title: "app.py")
        root.tabState.activate(try #require(root.tab(id: file)))

        #expect(root.tabState.copyForNewTab === workspace)
        let new = try #require(root.tabState.newTab(.shell, in: root.tabState.copyForNewTab))
        #expect(new.workspacePath == workspace.path)
        #expect(new.orderedPanes.map(\.directory) == [workspace.path])
    }

    // MARK: - ⇧⌘T

    @Test("⇧⌘T brings a workspace's closed tab back to its place in the workspace")
    func reopensInWorkspace() async throws {
        let (_, project) = await opened()
        project.tabState.newTab(.shell)
        let workspace = project.workspaces[0]
        for title in ["a", "b", "c"] {
            project.tabState.rename(try #require(project.tabState.newTab(.shell, in: workspace)), to: title)
        }
        project.tabState.close(project.openTabs[2], answer: .stop)
        project.tabState.activate(project.openTabs[0])

        project.tabState.reopenClosedTab()

        #expect(project.openTabs.map(\.customTitle) == [nil, "a", "b", "c"])
        #expect(project.activeTab?.customTitle == "b")
        #expect(project.activeTab?.workspacePath == workspace.path)
    }

    @Test("⇧⌘T skips the tabs of a workspace that went, even when another took its folder")
    func skipsGoneWorkspace() async throws {
        let (_, project) = await opened()
        project.tabState.rename(project.tabState.newTab(.shell), to: "main")
        let workspace = project.workspaces[0]
        let own = try #require(project.tabState.newTab(.shell, in: workspace))
        project.tabState.close(project.openTabs[0], answer: .stop)
        project.tabState.close(own, answer: .stop)
        project.model.workspaces = [
            WorkspaceModel(path: workspace.path, isMain: false, branch: "feature/other", folderName: "ws-1")
        ]

        project.tabState.reopenClosedTab()

        #expect(project.openTabs.map(\.customTitle) == ["main"])
        project.tabState.reopenClosedTab()
        #expect(project.openTabs.count == 1)
    }

    @Test("⇧⌘T leaves the tabs a move of the workspace closed")
    func leavesMovedTabs() async throws {
        let (_, project) = await opened()
        project.tabState.newTab(.shell, in: project.workspaces[0])
        _ = project.closeTabsForMove(of: project.workspaces[0])
        project.tabState.reopenClosedTab()
        #expect(project.openTabs.isEmpty)
    }

    @Test("The order of a workspace's tabs survives a restart")
    func orderPersists() async throws {
        let (harness, project) = await opened()
        let workspace = project.workspaces[0]
        for title in ["a", "c"] {
            project.tabState.rename(try #require(project.tabState.newTab(.shell, in: workspace)), to: title)
        }
        project.tabState.activate(project.openTabs[0])
        project.tabState.rename(try #require(project.tabState.newTab(.shell, in: workspace)), to: "b")

        harness.store.appWindows.closeProject(project)
        let again = await harness.store.opened(harness.root)

        #expect(again.openTabs.map(\.customTitle) == ["a", "b", "c"])
        #expect(again.openTabs.allSatisfy { $0.workspacePath == again.workspaces[0].path })
        #expect(again.activeTab?.customTitle == "b")
    }
}
