import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Row menu")
struct RowMenuTests {
    @Test("A row with a tab brings it forward and shows no menu")
    func rowWithTab() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let tab = project.openNewTabForTest(.shell, in: workspace)
        project.newTab(.shell)
        #expect(project.activeTab !== tab)
        #expect(project.clickRow(workspace) == .showedTab)
        #expect(project.activeTab === tab)
    }

    @Test("A row without tabs opens nothing and gets its menu")
    func rowWithoutTabs() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let tabs = project.tabs.count
        #expect(project.clickRow(workspace) == .opensMenu)
        #expect(project.tabs.count == tabs)
        #expect(project.tab(for: workspace) == nil)
    }

    @Test("The main row without tabs gets its menu and opens nothing")
    func mainWithoutTabs() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        for tab in project.mainTabs { project.close(tab, answer: .stop) }
        #expect(project.clickRow(project.main) == .opensMenu)
        #expect(project.mainTabs.isEmpty)
    }

    @Test("New claude and New shell open in the row's folder; a tab that appeared meanwhile takes a split")
    func actions() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let folder = harness.folder(".worktrees/ws-1")
        harness.files.add(folder, .folder)
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        #expect(project.clickRow(workspace) == .opensMenu)
        project.openNewTab(.shell, in: workspace)
        let shellTab = try #require(project.tab(for: workspace))
        #expect(project.activeTab === shellTab)
        #expect(shellTab.orderedPanes.map(\.kind) == [.shell])
        #expect(shellTab.orderedPanes.first?.directory == workspace.path)
        // A tab that appeared while the menu was open takes the new claude as a split.
        project.openNewTab(.claude, in: workspace)
        #expect(project.tabs(for: workspace).count == 1)
        #expect(shellTab.orderedPanes.map(\.kind) == [.shell, .claude])

        let mainTabs = project.mainTabs.count
        project.openNewTab(.claude, in: project.main)
        #expect(project.mainTabs.count == mainTabs + 1)
        #expect(project.activeTab?.agentPane?.kind == .claude)
    }
}

extension ProjectStore {
    /// A tab of `workspace` with one pane, as the row menu's New items open it.
    fileprivate func openNewTabForTest(_ kind: AgentKind, in workspace: WorkspaceModel) -> TabModel? {
        openNewTab(kind, in: workspace)
        return tab(for: workspace)
    }
}
