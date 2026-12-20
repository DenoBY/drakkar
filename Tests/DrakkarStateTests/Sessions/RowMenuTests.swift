import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Row menu", .hangGuard)
struct RowMenuTests {
    @Test("A row with a tab brings it forward and shows no menu")
    func rowWithTab() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let tab = project.openNewTabForTest(.shell, in: workspace)
        project.tabState.newTab(.shell)
        #expect(project.activeTab !== tab)
        #expect(project.tabState.clickRow(workspace) == .showedTab)
        #expect(project.activeTab === tab)
    }

    @Test("A row without tabs opens nothing and gets its menu")
    func rowWithoutTabs() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let tabs = project.tabs.count
        #expect(project.tabState.clickRow(workspace) == .opensMenu)
        #expect(project.tabs.count == tabs)
        #expect(project.tabState.tab(for: workspace) == nil)
    }

    @Test("The main row without tabs gets its menu and opens nothing")
    func mainWithoutTabs() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        for tab in project.mainTabs { project.tabState.close(tab, answer: .stop) }
        #expect(project.tabState.clickRow(project.main) == .opensMenu)
        #expect(project.mainTabs.isEmpty)
    }

    @Test("New claude and New shell open in the row's folder; a tab that appeared meanwhile takes a split")
    func actions() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let folder = harness.folder(".worktrees/ws-1")
        harness.files.add(folder, .folder)
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        #expect(project.tabState.clickRow(workspace) == .opensMenu)
        project.tabState.openNewTab(.shell, in: workspace)
        let shellTab = try #require(project.tabState.tab(for: workspace))
        #expect(project.activeTab === shellTab)
        #expect(shellTab.orderedPanes.map(\.kind) == [.shell])
        #expect(shellTab.orderedPanes.first?.directory == workspace.path)
        // A tab that appeared while the menu was open takes the new claude as a split.
        project.tabState.openNewTab(.claude, in: workspace)
        #expect(project.tabs(for: workspace).count == 1)
        #expect(shellTab.orderedPanes.map(\.kind) == [.shell, .claude])

        let mainTabs = project.mainTabs.count
        project.tabState.openNewTab(.claude, in: project.main)
        #expect(project.mainTabs.count == mainTabs + 1)
        #expect(project.activeTab?.agentPane?.kind == .claude)
    }

    /// The rows whose menus opened, in order.
    private final class OpenedMenus {
        var rows: [String] = []
    }

    @Test("Of two quick clicks on rows without tabs, only the last one's menu opens, whichever read ends last")
    func lastClickOpens() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1", "ws-2"]))
        let project = await harness.open()
        let first = try #require(project.workspaces.first { $0.folderName == "ws-1" })
        let second = try #require(project.workspaces.first { $0.folderName == "ws-2" })
        let firstRead = Latch(endsOnCancellation: false)
        harness.sessions.heldFolders.withLock { $0[first.path] = firstRead }
        let clicks = RowClicks()
        let opened = OpenedMenus()

        let firstMenu = try #require(clicks.click(first, of: project) { _ in opened.rows.append("ws-1") })
        let secondMenu = try #require(clicks.click(second, of: project) { _ in opened.rows.append("ws-2") })
        await secondMenu.value
        #expect(opened.rows == ["ws-2"])
        firstRead.open()
        await firstMenu.value
        #expect(opened.rows == ["ws-2"])

        // A click on a row with a tab drops the menu a click before it still reads for.
        firstRead.close()
        let held = try #require(clicks.click(first, of: project) { _ in opened.rows.append("ws-1") })
        _ = project.openNewTabForTest(.shell, in: second)
        #expect(clicks.click(second, of: project) { _ in opened.rows.append("ws-2") } == nil)
        firstRead.open()
        await held.value
        #expect(opened.rows == ["ws-2"])
    }
}

extension ProjectStore {
    /// A tab of `workspace` with one pane, as the row menu's New items open it.
    fileprivate func openNewTabForTest(_ kind: AgentKind, in workspace: WorkspaceModel) -> TabModel? {
        tabState.openNewTab(kind, in: workspace)
        return tabState.tab(for: workspace)
    }
}
