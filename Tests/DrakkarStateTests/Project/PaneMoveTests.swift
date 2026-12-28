import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Moving a pane to a tab")
struct PaneMoveTests {
    /// A project whose workspace `fix` has one tab split into an agent and two shells.
    private struct Setup {
        let harness: Harness
        let project: ProjectStore
        let workspace: WorkspaceModel
        let tab: TabModel
    }

    private func splitWorkspace() async throws -> Setup {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix"]))
        let project = await harness.open()
        project.tabState.newTab(.shell)
        let workspace = try #require(project.workspaces.first)
        project.tabState.open(workspace)
        let tab = try #require(project.tabState.tab(for: workspace))
        project.tabState.split(.sideBySide, kind: .shell, in: tab)
        project.tabState.split(.stacked, kind: .shell, in: tab)
        return Setup(harness: harness, project: project, workspace: workspace, tab: tab)
    }

    @Test("⌃⌘T puts the pane in a new tab right after its own, with the same process; one pane cannot")
    func moveToNewTab() async throws {
        let setup = try await splitWorkspace()
        let (project, workspace, tab) = (setup.project, setup.workspace, setup.tab)
        let pane = try #require(tab.orderedPanes.last)
        let command = pane.command
        let generation = pane.generation
        let others = tab.orderedPanes.dropLast().map(\.id)
        #expect(project.tabState.canMoveToNewTab(pane))

        let moved = try #require(project.tabState.move(pane, to: .newTabAfter(tab.id)))
        #expect(project.tabs(for: workspace).map(\.id) == [tab.id, moved.id])
        #expect(project.activeTabID == moved.id)
        #expect(moved.panes[pane.id] === pane)
        #expect(moved.focusedPaneID == pane.id)
        #expect(tab.orderedPanes.map(\.id) == Array(others))
        #expect(tab.panes[pane.id] == nil)
        // The pane keeps its terminal: nothing asks for a new process.
        #expect(pane.generation == generation)
        #expect(pane.command == command)
        #expect(!project.tabState.canMoveToNewTab(pane))
        #expect(project.tabState.move(pane, to: .newTabAfter(moved.id)) == nil)
    }

    @Test func agentAloneInItsTabStaysKnownToTheHostAsItMovesToAnother() async throws {
        let setup = try await splitWorkspace()
        let (project, harness, tab) = (setup.project, setup.harness, setup.tab)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { await harness.hostTurn(of: pane) != nil })
        for destination in [PaneDestination.tab(tab.id), .pane(try #require(tab.orderedPanes.last).id, .left)] {
            let alone = try #require(project.tabState.move(pane, to: .newTabAfter(tab.id)))
            #expect(project.tabState.move(pane, to: destination) === tab)
            #expect(!project.tabs(for: setup.workspace).contains { $0 === alone })
            await harness.store.agentRuns.agentPlacements.sent()
            await harness.noticesTold()
            #expect(await harness.hostTurn(of: pane) != nil)
        }
    }

    @Test("A new tab opens next to the main tab it was put by, not after the workspaces' tabs")
    func newTabPlace() async throws {
        let setup = try await splitWorkspace()
        let (project, fix) = (setup.project, setup.tab)
        let main = try #require(project.mainTabs.first)
        project.tabState.activate(main)
        let shell = try #require(project.tabState.split(.sideBySide, kind: .shell, in: main))
        let second = project.tabState.newTab(.shell)

        let moved = try #require(project.tabState.move(shell, to: .newTabBefore(second.id)))
        #expect(project.openTabs.map(\.id) == [main.id, moved.id, second.id, fix.id])
        #expect(project.mainNote.hasSuffix("3 tabs"))
    }

    @Test("Move to tab gives the pane the right half of a tab of its copy; an emptied tab closes")
    func moveToTab() async throws {
        let setup = try await splitWorkspace()
        let (project, workspace, tab) = (setup.project, setup.workspace, setup.tab)
        let pane = try #require(tab.orderedPanes.last)
        let moved = try #require(project.tabState.move(pane, to: .newTabAfter(tab.id)))
        #expect(project.tabState.moveTargets(for: pane).map(\.id) == [tab.id])
        let before = try #require(tab.tree)

        let back = try #require(project.tabState.move(pane, to: .tab(tab.id)))
        #expect(back === tab)
        #expect(tab.tree == .split(.sideBySide, ratio: 0.5, before, .pane(pane.id)))
        #expect(tab.focusedPaneID == pane.id)
        #expect(project.activeTabID == tab.id)
        #expect(!project.tabs.contains { $0 === moved })
        #expect(project.tabs(for: workspace).count == 1)
    }

    @Test("Only open terminal tabs of the same copy take a pane")
    func sameCopyOnly() async throws {
        let setup = try await splitWorkspace()
        let (project, fix) = (setup.project, setup.tab)
        let main = try #require(project.mainTabs.first)
        let pane = try #require(fix.orderedPanes.last)
        #expect(project.tabState.moveTargets(for: pane).isEmpty)
        #expect(!project.tabState.canMove(pane, to: .tab(main.id)))
        #expect(!project.tabState.canMove(pane, to: .newTabAfter(main.id)))
        #expect(!project.tabState.canMove(pane, to: .tab(fix.id)))
        let diff = project.tabState.showDiff(CustomTabContent(kind: "commit-diff", key: "abc", title: "abc"))
        #expect(!project.tabState.canMove(pane, to: .newTabAfter(diff.id)))
        #expect(project.tabState.move(pane, to: .tab(main.id)) == nil)
        #expect(fix.panes[pane.id] === pane)
    }

    @Test("A tab row shows the worst status among the agents of its panes")
    func tabShowsWorstAgent() async throws {
        let setup = try await splitWorkspace()
        let (harness, project, tab) = (setup.harness, setup.project, setup.tab)
        let first = try #require(tab.agentPane)
        project.tabState.split(.sideBySide, kind: .claude, in: tab)
        let second = try #require(tab.orderedPanes.last { $0.kind == .claude })
        #expect(first !== second)
        #expect(await eventually { second.command != nil })
        harness.store.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: second.hookSession, agentID: second.agentID)
        )
        harness.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: second.hookSession, agentID: second.agentID)
        )
        #expect(tab.statusPane === second)
        #expect(tab.status == .needsYou)
    }

    @Test("A workspace with two tabs: its row sums them up and opens the one shown last")
    func workspaceWithTwoTabs() async throws {
        let setup = try await splitWorkspace()
        let (harness, project, workspace, tab) = (setup.harness, setup.project, setup.workspace, setup.tab)
        let agent = try #require(tab.agentPane)
        let shell = try #require(tab.orderedPanes.last)
        let moved = try #require(project.tabState.move(shell, to: .newTabAfter(tab.id)))
        #expect(await eventually { agent.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: agent.hookSession, agentID: agent.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: agent.hookSession, agentID: agent.agentID)
        )
        #expect(project.note(for: workspace) == "needs you · 2 tabs")
        #expect(project.status(of: workspace) == .needsYou)
        #expect(project.tabState.tab(for: workspace) === moved)

        project.tabState.openMain()
        project.tabState.open(workspace)
        #expect(project.activeTabID == moved.id)
        project.tabState.activate(tab)
        project.tabState.openMain()
        project.tabState.open(workspace)
        #expect(project.activeTabID == tab.id)
    }

    @Test("The moved layout comes back after a restart, two tabs in the workspace")
    func restoreMovedLayout() async throws {
        let setup = try await splitWorkspace()
        let (harness, project, workspace, tab) = (setup.harness, setup.project, setup.workspace, setup.tab)
        let pane = try #require(tab.orderedPanes.last)
        project.tabState.move(pane, to: .newTabAfter(tab.id))
        let state = harness.store.stateKeeper.snapshot()
        let saved = try #require(state.windows.first?.projects.first?.workspaces.first { $0.path == workspace.path })
        #expect(saved.tabs.map(\.content.panes.count) == [2, 1])
        #expect(saved.selectedTab == 1)

        let again = Harness(repository: FakeRepository(workspaces: ["fix"]))
        again.appState.saved.withLock { value in
            var copy = state
            let old = harness.root.path(percentEncoded: false)
            let new = again.root.path(percentEncoded: false)
            copy.windows[0].projects[0].root = again.root
            for index in copy.windows[0].projects[0].workspaces.indices {
                let path = copy.windows[0].projects[0].workspaces[index].path.path(percentEncoded: false)
                copy.windows[0].projects[0].workspaces[index].path = URL(
                    filePath: path.replacingOccurrences(of: old, with: new),
                    directoryHint: .isDirectory
                )
            }
            if let selected = copy.windows[0].projects[0].selectedWorkspace?.path(percentEncoded: false) {
                copy.windows[0].projects[0].selectedWorkspace = URL(
                    filePath: selected.replacingOccurrences(of: old, with: new),
                    directoryHint: .isDirectory
                )
            }
            value = copy
        }
        await again.store.start(launchDirectory: nil)
        let restored = try #require(again.store.appWindows.projects.first)
        let copy = try #require(restored.workspaces.first)
        #expect(restored.tabs(for: copy).map(\.orderedPanes.count) == [2, 1])
        #expect(restored.activeTab === restored.tabs(for: copy).last)
    }

    @Test("A notification's click follows its pane to the tab it moved to")
    func notificationFollowsPane() async throws {
        let setup = try await splitWorkspace()
        let (harness, project, tab) = (setup.harness, setup.project, setup.tab)
        let agent = try #require(tab.agentPane)
        harness.store.appWindows.isActive = false
        #expect(await eventually { agent.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: agent.hookSession, agentID: agent.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: agent.hookSession, agentID: agent.agentID)
        )
        #expect(await eventually { harness.notifier.posted.withLock { $0.count } == 1 })
        let moved = try #require(project.tabState.move(agent, to: .newTabAfter(tab.id)))
        project.tabState.openMain()

        harness.store.showTab(id: tab.id.uuidString)
        #expect(project.activeTabID == moved.id)
        #expect(moved.focusedPaneID == agent.id)
    }

    @Test("Adding a pane on the right keeps the whole tree on the left")
    func addingRight() {
        let a = UUID()
        let b = UUID()
        let c = UUID()
        let tree = PaneTree.split(.stacked, ratio: 0.3, .pane(a), .pane(b))
        #expect(tree.addingRight(c) == .split(.sideBySide, ratio: 0.5, tree, .pane(c)))
        #expect(tree.addingRight(c).leaves == [a, b, c])
    }
}
