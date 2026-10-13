import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Project store")
struct ProjectStoreTests {
    @Test("Opening a repository adds a shell tab and lists only worktrees in .worktrees")
    func openRepository() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix"]))
        let project = await harness.open()
        #expect(project.repository == .git(hasCommits: true))
        #expect(project.workspaces.map(\.folderName) == ["fix"])
        #expect(project.tabs.count == 1)
        #expect(project.activeTab?.primaryKind == .shell)
        #expect(project.mainName == "main")
        #expect(project.mainNote == "uncommitted · 1 tab")
        #expect(project.main.additions == 5)
    }

    @Test("A plain folder has no workspaces; Initialize git turns it into a repository with a notice")
    func plainFolder() async {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let project = await harness.open()
        #expect(project.repository == .plainFolder)
        #expect(project.mainName == harness.root.lastPathComponent)
        await project.initializeGit()
        #expect(project.repository == .git(hasCommits: false))
        #expect(project.notice == .gitInitialized(branch: "main"))
    }

    @Test("New workspace without commits asks for a first commit, then creates it")
    func firstCommit() async {
        let harness = Harness(repository: FakeRepository(hasCommits: false))
        let project = await harness.open()
        await project.newWorkspace(agent: .claude)
        guard case .firstCommit(let agent, _) = project.dialog else {
            Issue.record("expected the first commit dialog")
            return
        }
        #expect(agent == .claude)
        #expect(await project.commitAllFiles(message: "Initial commit"))
        await project.firstCommitDone()
        #expect(project.workspaces.map(\.folderName) == ["ws-1"])
    }

    @Test("New workspace opens its agent tab; the row says starting until the first hook")
    func newWorkspace() async throws {
        let harness = Harness()
        let project = await harness.open()
        await project.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        guard let tab = project.tab(for: workspace) else {
            Issue.record("expected a workspace tab")
            return
        }
        #expect(project.activeTabID == tab.id)
        #expect(project.note(for: workspace) == "claude · starting")
        #expect(await eventually { tab.agentPane?.command != nil })
        #expect(tab.agentPane?.command?.command?.contains("--session-id") == true)
        #expect(harness.worktrees.createdOptions.withLock { $0.first?.base } == "main")
    }

    @Test("A failed workspace shows an error card that offers the next name")
    func workspaceError() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.failNext.withLock { $0 = true }
        await project.newWorkspace(agent: .claude)
        let error = try #require(project.workspaceError)
        #expect(error.name == "ws-1")
        #expect(error.suggestedName == "ws-2")
        #expect(error.explanation == "The branch is in use by another folder. Nothing was created.")
        #expect(project.workspaces.isEmpty)
        await project.retryWorkspaceWithSuggestedName()
        #expect(project.workspaceError == nil)
        #expect(project.workspaces.map(\.folderName) == ["ws-2"])
    }

    @Test("Closing a busy agent asks; Keep running hides the tab and the row reopens the same one")
    func keepRunning() async {
        let harness = Harness()
        let project = await harness.open()
        await project.newWorkspace(agent: .claude)
        guard let workspace = project.workspaces.first, let tab = project.tab(for: workspace),
            let pane = tab.agentPane
        else {
            Issue.record("expected a workspace tab")
            return
        }
        harness.store.handle(HookEvent(name: .userPromptSubmit, sessionID: "s", agentID: pane.agentID))
        #expect(tab.isBusy)
        project.requestClose(tab)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [tab.id])))
        project.answerClose(.keepRunning)
        #expect(!tab.isOpen)
        #expect(project.tabs.contains { $0 === tab })
        #expect(project.note(for: workspace) == "No tab open · click to open")
        #expect(project.status(of: workspace) == .working)
        project.open(workspace)
        #expect(tab.isOpen)
        #expect(project.activeTabID == tab.id)
    }

    @Test("Stop closes the tab and marks the workspace stopped")
    func stop() async {
        let harness = Harness()
        let project = await harness.open()
        await project.newWorkspace(agent: .claude)
        guard let workspace = project.workspaces.first, let tab = project.tab(for: workspace),
            let pane = tab.agentPane
        else { return }
        harness.store.handle(
            HookEvent(name: .permissionRequest, sessionID: "s", agentID: pane.agentID, toolName: "Bash")
        )
        #expect(pane.displayStatus == .needsYou)
        project.requestClose(tab)
        project.answerClose(.stop, dontAskAgain: true)
        #expect(project.tab(for: workspace) == nil)
        #expect(project.note(for: workspace) == "claude · stopped")
        #expect(await eventually { harness.settings.current.withLock { !$0.askBeforeClosingRunningPane } })
    }

    @Test("Close other tabs closes idle ones at once and asks about the busy ones")
    func closeOthers() async {
        let harness = Harness()
        let project = await harness.open()
        let keep = project.newTab(.shell)
        let busy = project.newTab(.claude)
        #expect(await eventually { busy.agentPane?.command != nil })
        if let pane = busy.agentPane {
            harness.store.handle(HookEvent(name: .userPromptSubmit, sessionID: "s", agentID: pane.agentID))
        }
        project.closeOtherTabs(than: keep)
        #expect(project.tabs.count == 2)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [busy.id])))
        #expect(project.activeTabID == keep.id)
    }

    @Test("Hook events set the status; a hidden agent that needs you is notified")
    func notifications() async {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.newTab(.claude)
        guard let pane = tab.agentPane else { return }
        harness.store.isActive = false
        harness.store.handle(HookEvent(name: .sessionStart, sessionID: "s1", agentID: pane.agentID))
        #expect(pane.statusWord == "idle")
        harness.store.handle(
            HookEvent(name: .permissionRequest, sessionID: "s1", agentID: pane.agentID, toolName: "Bash")
        )
        #expect(project.status == .needsYou)
        #expect(project.counts.needsYou == 1)
        #expect(await eventually { harness.notifier.posted.withLock { $0.count } == 1 })
        #expect(harness.notifier.posted.withLock { $0.first?.kind } == .needsYou)
    }

    @Test("Without claude the pane says not found; choosing one starts it")
    func claudeNotFound() async {
        let harness = Harness()
        let project = await harness.open()
        harness.locator.missing.withLock { $0 = true }
        let tab = project.newTab(.claude)
        #expect(await eventually { tab.agentPane?.claudeMissing != nil })
        #expect(project.counts.failures == ["not found"])
        harness.locator.missing.withLock { $0 = false }
        await harness.store.useClaude(at: "/bin/claude")
        #expect(await eventually { tab.agentPane?.command != nil })
        #expect(harness.store.settings.claudePath == "/bin/claude")
    }

    @Test("An exited agent keeps its pane; Restart resumes the session it had")
    func exitAndRestart() async {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.newTab(.claude)
        guard let pane = tab.agentPane else { return }
        #expect(await eventually { pane.command != nil })
        harness.store.handle(HookEvent(name: .userPromptSubmit, sessionID: "s9", agentID: pane.agentID))
        project.paneExited(pane, code: 1)
        #expect(pane.status == .exited(code: 1))
        #expect(pane.exit?.code == 1)
        let generation = pane.generation
        project.paneRequestedClose(pane)
        #expect(await eventually { pane.generation > generation })
        #expect(pane.exit == nil)
        #expect(pane.command?.command?.contains("--resume s9") == true)
    }

    @Test("Splits add panes next to the focused one; the last pane closes the tab")
    func splits() async {
        let harness = Harness()
        let project = await harness.open()
        guard let tab = project.activeTab, let first = tab.focusedPane else { return }
        let right = project.split(.sideBySide, kind: .shell)
        let below = project.split(.stacked, kind: .shell)
        #expect(tab.orderedPanes.map(\.id) == [first.id, right?.id, below?.id].compactMap(\.self))
        project.requestCloseFocusedPane()
        project.requestCloseFocusedPane()
        project.requestCloseFocusedPane()
        #expect(project.tabs.isEmpty)
        #expect(project.activeTabID == nil)
    }

    @Test("Rename changes the row and tab names, not the folder")
    func rename() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        guard let workspace = project.workspaces.first else { return }
        project.beginRename(.workspace(workspace.path))
        project.rename(workspace, to: "  reattach  ")
        #expect(workspace.name == "reattach")
        #expect(workspace.folderName == "ws-1")
        #expect(project.renaming == nil)
        #expect(project.isWorkspaceNameTaken("reattach"))
        #expect(project.freeName(basedOn: "ws-1") == "ws-1-2")
    }

    @Test("Saved layout restores tabs, splits and the agent's session")
    func restore() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.newTab(.claude)
        project.split(.sideBySide, kind: .shell, in: tab)
        guard let pane = tab.agentPane else { return }
        #expect(await eventually { pane.command != nil })
        harness.store.handle(HookEvent(name: .userPromptSubmit, sessionID: "kept", agentID: pane.agentID))
        let state = harness.store.snapshot()
        #expect(state.windows.first?.projects.first?.workspaces.first?.tabs.count == 2)

        let again = Harness()
        again.appState.saved.withLock { value in
            var moved = state
            moved.windows[0].projects[0].root = again.root
            moved.windows[0].projects[0].workspaces[0].path = again.root
            value = moved
        }
        await again.store.start(launchDirectory: nil)
        let restored = try #require(again.store.projects.first)
        #expect(restored.tabs.count == 2)
        let agent = restored.tabs.first { $0.agentPane != nil }
        #expect(agent?.orderedPanes.count == 2)
        #expect(await eventually { agent?.agentPane?.command?.command?.contains("--resume kept") == true })
    }
}

@Suite("Pane tree")
struct PaneTreeTests {
    @Test("Inserting splits the target and keeps reading order")
    func insert() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let tree = PaneTree.pane(a).inserting(b, beside: a, axis: .sideBySide).inserting(c, beside: a, axis: .stacked)
        #expect(tree.leaves == [a, c, b])
        #expect(tree.firstLeaf == a)
    }

    @Test("Removing a pane gives its space to the sibling; the last one leaves nothing")
    func remove() {
        let (a, b) = (UUID(), UUID())
        let tree = PaneTree.pane(a).inserting(b, beside: a, axis: .sideBySide)
        #expect(tree.removing(a) == .pane(b))
        #expect(PaneTree.pane(a).removing(a) == nil)
        #expect(tree.removing(UUID()) == tree)
    }

    @Test("The suggested name after a failed one counts up")
    func nextName() {
        #expect(ProjectStore.nextName(after: "ws-4") == "ws-5")
        #expect(ProjectStore.nextName(after: "ring-buffer") == "ring-buffer-2")
    }
}
