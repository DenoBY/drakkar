import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

extension Harness {
    /// Saves preferences for the project as a previous launch would have.
    ///
    /// - Parameters:
    ///   - names: Workspace names by folder name in `.worktrees`.
    ///   - setupCommand: The setup script to keep.
    /// - Returns: The key a workspace folder name is saved under.
    @discardableResult
    func savePreferences(names: [String: String], setupCommand: String? = nil) -> (String) -> String {
        let root = self.root
        let key = { (name: String) in
            PathKey.normalized(root.appending(path: ".worktrees/\(name)", directoryHint: .isDirectory))
        }
        let entry = ProjectPreferences(
            root: root,
            setupCommand: setupCommand,
            workspaceNames: Dictionary(uniqueKeysWithValues: names.map { (key($0.key), $0.value) })
        )
        preferences.entries.withLock { $0 = [entry] }
        return key
    }
}

@MainActor
@Suite("Project store")
struct ProjectStoreTests {
    @Test("Opening a repository opens no tab and lists only worktrees in .worktrees")
    func openRepository() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix"]))
        let project = await harness.open()
        #expect(project.repository == .git(hasCommits: true))
        #expect(project.workspaces.map(\.folderName) == ["fix"])
        #expect(project.tabs.isEmpty)
        #expect(project.activeTabID == nil)
        #expect(project.viewState.mode == .workspaces)
        #expect(project.mainName == "main")
        #expect(project.mainNote == "uncommitted · no tabs open")
        #expect(project.main.additions == 5)
    }

    @Test("A plain folder has no workspaces; Initialize git turns it into a repository with a notice")
    func plainFolder() async {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let project = await harness.open()
        #expect(project.repository == .plainFolder)
        #expect(project.mainName == harness.root.lastPathComponent)
        await project.gitState.initializeGit()
        #expect(project.repository == .git(hasCommits: false))
        #expect(project.notice == .gitInitialized(branch: "main"))
    }

    @Test("New workspace without commits asks for a first commit, then creates it")
    func firstCommit() async {
        let harness = Harness(repository: FakeRepository(hasCommits: false))
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        guard case .firstCommit(let agent, _) = project.dialog else {
            Issue.record("expected the first commit dialog")
            return
        }
        #expect(agent == .claude)
        harness.git.repository.withLock { $0.hasCommits = true }
        await project.creations.firstCommitDone()
        #expect(project.workspaces.map(\.folderName) == ["ws-1"])
    }

    @Test("New workspace opens its agent tab; the row says starting until the first hook")
    func newWorkspace() async throws {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        guard let tab = project.tabState.tab(for: workspace) else {
            Issue.record("expected a workspace tab")
            return
        }
        #expect(project.activeTabID == tab.id)
        #expect(project.note(for: workspace) == "starting")
        #expect(await eventually { tab.agentPane?.command != nil })
        #expect(tab.agentPane?.command?.command?.contains("--session-id") == true)
        #expect(harness.worktrees.createdOptions.withLock { $0.first?.base } == "main")
    }

    @Test("A failed workspace shows an error card that offers the next name")
    func workspaceError() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.failNext.withLock { $0 = true }
        await project.creations.newWorkspace(agent: .claude)
        let error = try #require(project.creations.error)
        #expect(error.name == "ws-1")
        #expect(error.suggestedName == "ws-2")
        #expect(error.explanation == "The branch is in use by another folder. Nothing was created.")
        #expect(error.cause == .name)
        #expect(project.workspaces.isEmpty)
        await project.creations.retryWorkspaceWithSuggestedName()
        #expect(project.creations.error == nil)
        // The folder is always the next free ws-N; nothing failed for real in the fake, so that is ws-1 again.
        #expect(project.workspaces.map(\.folderName) == ["ws-1"])
    }

    @Test("Closing a busy agent asks; Keep running hides the tab and the row reopens the same one")
    func keepRunning() async {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        guard let workspace = project.workspaces.first, let tab = project.tabState.tab(for: workspace),
            let pane = tab.agentPane
        else {
            Issue.record("expected a workspace tab")
            return
        }
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(tab.isBusy)
        project.tabState.requestClose(tab)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [tab.id])))
        project.tabState.answerClose(.keepRunning)
        #expect(!tab.isOpen)
        #expect(project.tabs.contains { $0 === tab })
        #expect(project.note(for: workspace) == "No tab open · click to open")
        #expect(project.status(of: workspace) == .working)
        project.tabState.open(workspace)
        #expect(tab.isOpen)
        #expect(project.activeTabID == tab.id)
    }

    @Test("Stop closes the tab and marks the workspace stopped")
    func stop() async throws {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let tab = try #require(project.tabState.tab(for: workspace))
        let pane = try #require(tab.agentPane)
        harness.store.handle(
            ClaudeHookEvent(
                name: .permissionRequest,
                sessionID: pane.hookSession,
                agentID: pane.agentID,
                toolName: "Bash"
            )
        )
        #expect(pane.displayStatus == .needsYou)
        project.tabState.requestClose(tab)
        project.tabState.answerClose(.stop, dontAskAgain: true)
        #expect(project.tabState.tab(for: workspace) == nil)
        #expect(project.note(for: workspace) == "stopped")
        #expect(await eventually { harness.settings.current.withLock { !$0.askBeforeClosingWorkingAgent } })
        #expect(harness.settings.current.withLock { $0.askBeforeClosingRunningPane })
    }

    @Test("A workspace row's note leaves out the agent's name; a shell's keeps its word")
    func noteWithoutAgentName() async throws {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let pane = try #require(project.tabState.tab(for: workspace)?.agentPane)
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(project.note(for: workspace) == "working")
        #expect(project.noteNamingAgent(for: workspace) == WorkspaceNote(agent: .claude, text: "working"))
        workspace.markMerged(tip: "abc")
        #expect(project.note(for: workspace) == "working · merged")
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        #expect(project.note(for: workspace) == "merged")

        await project.creations.newWorkspace(agent: .shell)
        let shell = try #require(project.workspaces.first { $0 !== workspace })
        #expect(project.noteNamingAgent(for: shell) == WorkspaceNote(agent: nil, text: "shell"))
        shell.markMerged(tip: "def")
        #expect(project.note(for: shell) == "shell · merged")
    }

    /// What the host tells kept a merged `workspace`: edits of `paths`, or ones it could not read.
    private func notCarried(_ paths: [String]?, of workspace: WorkspaceModel) -> LostAgentFiles {
        LostAgentFiles(
            worktree: workspace.path,
            name: workspace.name,
            isTarget: true,
            edits: paths.map { .files($0) } ?? .unreadable,
            base: "main"
        )
    }

    @Test("A merged workspace's row says the synced files the host found not carried; Review and a busy agent do not")
    func mergedRowSaysFilesNotCarried() async throws {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let pane = try #require(project.tabState.tab(for: workspace)?.agentPane)
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        workspace.notCarried = notCarried(["CLAUDE.md"], of: workspace)
        #expect(project.rowNote(for: workspace) == "done")
        workspace.markMerged(tip: "abc")
        #expect(project.rowNote(for: workspace) == "merged · 1 file not carried")
        #expect(project.rowTip(for: workspace) == "1 synced file not carried to main")
        #expect(project.note(for: workspace) == "merged")

        workspace.notCarried = notCarried(["CLAUDE.md", ".claude/a.md"], of: workspace)
        #expect(project.rowNote(for: workspace) == "merged · 2 files not carried")
        #expect(project.rowTip(for: workspace) == "2 synced files not carried to main")

        workspace.notCarried = notCarried(nil, of: workspace)
        #expect(project.rowNote(for: workspace) == "merged")
        #expect(project.rowTip(for: workspace) == nil)

        workspace.notCarried = notCarried(["CLAUDE.md"], of: workspace)
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(project.rowNote(for: workspace) == "working · merged")
        #expect(project.rowTip(for: workspace) == nil)
    }

    @Test("A merged row of several tabs: a finished agent's word gives way to merged, the count to the reason")
    func mergedRowOfSeveralTabs() async throws {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let pane = try #require(project.tabState.tab(for: workspace)?.agentPane)
        project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        #expect(project.note(for: workspace) == "done · 2 tabs")
        workspace.markMerged(tip: "abc")
        #expect(project.note(for: workspace) == "merged · 2 tabs")
        #expect(project.rowNote(for: workspace) == "merged · 2 tabs")
        #expect(project.rowTip(for: workspace) == nil)

        workspace.notCarried = notCarried(["CLAUDE.md", ".claude/a.md"], of: workspace)
        #expect(project.rowNote(for: workspace) == "merged · 2 files not carried")
        #expect(project.rowTip(for: workspace) == "2 synced files not carried to main")
        #expect(project.note(for: workspace) == "merged · 2 tabs")

        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(project.rowNote(for: workspace) == "working · merged · 2 tabs")
        #expect(project.rowTip(for: workspace) == nil)
    }

    @Test("Close other tabs closes idle ones at once and asks about the busy ones")
    func closeOthers() async {
        let harness = Harness()
        let project = await harness.open()
        let keep = project.tabState.newTab(.shell)
        let busy = project.tabState.newTab(.claude)
        #expect(await eventually { busy.agentPane?.command != nil })
        if let pane = busy.agentPane {
            harness.store.handle(
                ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
            )
        }
        project.tabState.closeOtherTabs(than: keep)
        #expect(project.tabs.count == 2)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [busy.id])))
        #expect(project.activeTabID == keep.id)
    }

    @Test("Hook events set the status; a hidden agent that needs you is notified")
    func notifications() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        // A real agent's hooks come once its program started: the host tells of them only then.
        #expect(await eventually { pane.command != nil })
        harness.store.appWindows.isActive = false
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.hookSession, agentID: pane.agentID))
        #expect(pane.statusWord == "idle")
        harness.store.handle(
            ClaudeHookEvent(
                name: .permissionRequest,
                sessionID: pane.hookSession,
                agentID: pane.agentID,
                toolName: "Bash"
            )
        )
        #expect(project.status == .needsYou)
        #expect(pane.displayStatus == .needsYou)
        #expect(await eventually { harness.notifier.posted.withLock { $0.count } == 1 })
        #expect(harness.notifier.posted.withLock { $0.first?.kind } == .needsYou)
    }

    @Test("Notifications turned off in System Settings show once Drakkar is active again")
    func notificationPermission() async {
        let harness = Harness()
        _ = await harness.open()
        #expect(await eventually { harness.store.appNotices.notificationPermission == .allowed })
        harness.notifier.permissionNow.withLock { $0 = .denied }
        harness.store.appNotices.refreshNotifications()
        #expect(await eventually { harness.store.appNotices.notificationPermission == .denied })
    }

    @Test("Notification bodies are plain text")
    func bodyText() {
        #expect(AppNotices.notificationBody(.finished, detail: nil) == "Finished")
        #expect(AppNotices.notificationBody(.needsYou, detail: "Asks to run · make") == "Asks to run · make")
        #expect(AppNotices.notificationBody(.needsYou, detail: nil) == "Waiting for your confirmation")
    }

    @Test("A finished agent is notified; a click focuses its pane")
    func finishedAndClick() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        // A real agent's hooks come once its program started: the host tells of them only then.
        #expect(await eventually { pane.command != nil })
        harness.store.appWindows.isActive = false
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.hookSession, agentID: pane.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        #expect(await eventually { harness.notifier.posted.withLock { $0.count } == 1 })
        #expect(harness.notifier.posted.withLock { $0.first?.body } == "Finished")
        project.viewState.mode = .sessions
        tab.focusedPaneID = nil
        harness.store.showTab(id: tab.id.uuidString)
        #expect(project.viewState.mode == .workspaces)
        #expect(project.activeTabID == tab.id)
        #expect(tab.focusedPaneID == pane.id)
        #expect(harness.store.appWindows.windowToFocus != nil)
    }

    @Test("Without claude the pane says not found; choosing one starts it")
    func claudeNotFound() async {
        let harness = Harness()
        let project = await harness.open()
        harness.locator.missing.withLock { $0 = true }
        let tab = project.tabState.newTab(.claude)
        #expect(await eventually { tab.agentPane?.launch.unready != nil })
        #expect(tab.agentPane?.statusWord == "not found")
        #expect(tab.agentPane?.displayStatus.isFailure == true)
        harness.locator.missing.withLock { $0 = false }
        await harness.store.useAgent(.claude, at: "/bin/claude")
        #expect(await eventually { tab.agentPane?.command != nil })
        #expect(harness.store.settings.agentPaths[.claude] == "/bin/claude")
    }

    @Test("An exited agent keeps its pane; Restart resumes the session it had")
    func exitAndRestart() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let session = try #require(pane.sessionID)
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: session, agentID: pane.agentID))
        project.panePrograms.paneExited(pane, code: 1)
        #expect(pane.status == .exited(code: 1))
        #expect(pane.exit?.code == 1)
        let generation = pane.generation
        project.tabState.paneRequestedClose(pane)
        #expect(await eventually { pane.generation > generation })
        #expect(pane.exit == nil)
        #expect(pane.command?.command?.contains("--resume \(session)") == true)
    }

    @Test("Restart of a running agent starts it again once the old one ended, without an exit in between")
    func restartRunning() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        let generation = pane.generation
        var isEnded = false
        project.panePrograms.restartRunning(pane) { isEnded = true }
        #expect(isEnded)
        #expect(pane.generation == generation)
        project.panePrograms.paneExited(pane, code: 129)
        #expect(pane.exit == nil)
        #expect(await eventually { pane.generation > generation && pane.command != nil })
        project.panePrograms.paneExited(pane, code: 1)
        #expect(pane.exit?.code == 1)
    }

    @Test("Splits add panes next to the focused one; the last pane closes the tab")
    func splits() async throws {
        let harness = Harness()
        let project = await harness.open()
        // A project opens without a tab.
        let tab = project.tabState.newTab(.shell)
        let first = try #require(tab.focusedPane)
        let right = project.tabState.split(.sideBySide, kind: .shell)
        let below = project.tabState.split(.stacked, kind: .shell)
        #expect(tab.orderedPanes.map(\.id) == [first.id, right?.id, below?.id].compactMap(\.self))
        project.tabState.requestCloseFocusedPane(.prompt)
        project.tabState.requestCloseFocusedPane(.prompt)
        project.tabState.requestCloseFocusedPane(.prompt)
        #expect(project.tabs.isEmpty)
        #expect(project.activeTabID == nil)
    }

    @Test("Rename changes the row and tab names, not the folder")
    func rename() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        project.viewState.beginRename(.workspace(workspace.path))
        project.tabState.rename(workspace, to: "  reattach  ")
        #expect(workspace.name == "reattach")
        #expect(workspace.folderName == "ws-1")
        #expect(project.viewState.renaming == nil)
        #expect(project.creations.isWorkspaceNameTaken("reattach"))
        #expect(project.creations.isWorkspaceNameTaken("ws-1"))
    }

    @Test("A closed project starts no merge or agent-file checks, as a refresh that ends after the close asks")
    func closedSchedulesNoChecks() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        workspace.record.createdBy = .agent
        harness.store.appWindows.closeProject(project)
        project.removals.scheduleMergeChecks(after: [workspace])
        project.agentCopies.scheduleAgentFileChecks(after: [workspace])
        #expect(project.removals.mergeCheckTask == nil)
        #expect(project.agentCopies.agentFileCheckTask == nil)
    }

    @Test("Custom tabs are not main tabs: no row under YOUR BRANCH, not in its tab count")
    func customTabsNotMain() async {
        let harness = Harness()
        let project = await harness.open()
        let shell = project.tabState.newTab(.shell)
        project.tabState.showDiff(CustomTabContent(kind: "commit-diff", key: "k", title: "a.swift"))
        #expect(project.mainTabs.count == 1)
        #expect(project.mainNote == "uncommitted")
        project.tabState.openMain()
        #expect(project.activeTab === shell)
    }

    @Test(
        "The main row with its one tab folded says the state alone, nothing when clean; with more it counts them",
        arguments: [
            (FakeRepository(changes: 2), ["uncommitted · no tabs open", "uncommitted", "uncommitted · 2 tabs"]),
            (FakeRepository(changes: 0), ["no tabs open", "", "2 tabs"]),
            (
                FakeRepository(hasCommits: false, changes: 0),
                ["no commits yet · no tabs open", "no commits yet", "no commits yet · 2 tabs"]
            ),
        ]
    )
    func mainNoteByTabs(repository: FakeRepository, notes: [String]) async {
        let project = await Harness(repository: repository).open()
        var seen = [project.mainNote]
        project.tabState.newTab(.shell)
        seen.append(project.mainNote)
        project.tabState.newTab(.shell)
        seen.append(project.mainNote)
        #expect(seen == notes)
    }

    @Test("Custom tabs sit at the end of the strip, after main's and the workspaces' tabs")
    func customTabsLast() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        project.tabState.newTab(.shell)
        let diff = project.tabState.showDiff(CustomTabContent(kind: "commit-diff", key: "k", title: "a.swift"))
        let claude = project.tabState.newTab(.claude)
        project.tabState.open(project.workspaces[0])
        #expect(project.openTabs.last === diff)
        #expect(project.openTabs.count == 4)
        #expect(project.openTabs[1] === claude)
    }

    @Test("A workspace's name and the project's setup script survive a restart; a gone folder's name is dropped")
    func preferences() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1", "ws-2"]))
        let project = await harness.open()
        project.tabState.rename(project.workspaces[0], to: "reattach")
        project.tabState.rename(project.workspaces[1], to: "docs")
        project.settings.saveWorkspaceSettings(
            setup: "uv sync",
            teardown: nil,
            copy: AgentDefinitions.known.registry.defaultCopy
        )
        let entries = harness.preferences.entries.withLock { $0 }
        #expect(entries.first?.workspaceNames.count == 2)

        let again = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let old = PathKey.normalized(harness.root)
        let new = PathKey.normalized(again.root)
        again.preferences.entries.withLock { value in
            value = entries.map { entry in
                var entry = entry
                entry.root = again.root
                entry.workspaceNames = Dictionary(
                    uniqueKeysWithValues: entry.workspaceNames.map {
                        ($0.key.replacingOccurrences(of: old, with: new), $0.value)
                    }
                )
                return entry
            }
        }
        let reopened = await again.open()
        #expect(reopened.workspaces.first?.name == "reattach")
        #expect(reopened.settings.snapshot().setup == "uv sync")
        #expect(again.preferences.first?.workspaceNames.values.sorted() == ["reattach"])
    }

    @Test("A failed worktree list and a workspace made meanwhile keep the saved names; setup merges in")
    func namesSurviveFailedRefresh() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let key = harness.savePreferences(names: ["ws-1": "reattach"], setupCommand: "uv sync")
        harness.worktrees.failList.withLock { $0 = true }
        let project = await harness.open()
        #expect(project.workspaces.isEmpty)
        #expect(project.settings.snapshot().setup == "uv sync")
        project.settings.saveWorkspaceSettings(
            setup: "make setup",
            teardown: nil,
            copy: AgentDefinitions.known.registry.defaultCopy
        )
        await project.creations.newWorkspace(NewWorkspaceRequest(agent: .shell))
        let saved = harness.preferences.first
        #expect(saved?.workspaceNames == [key("ws-1"): "reattach"])
        #expect(saved?.setupCommand == "make setup")

        harness.worktrees.failList.withLock { $0 = false }
        await project.refreshGit()
        #expect(project.workspaces.first { $0.folderName == "ws-1" }?.name == "reattach")
    }

    @Test("Names saved under another workspaces folder are kept when Settings change it")
    func namesSurviveFolderChange() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let key = harness.savePreferences(names: ["ws-1": "reattach"])
        harness.settings.current.withLock { $0.worktreesFolder = ".wt" }
        let project = await harness.open()
        #expect(project.workspaces.isEmpty)
        #expect(harness.preferences.first?.workspaceNames == [key("ws-1"): "reattach"])
    }

    @Test("A saved name of a folder git no longer lists is forgotten")
    func goneNameForgotten() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let key = harness.savePreferences(names: ["ws-1": "reattach", "ws-9": "old"])
        let project = await harness.open()
        #expect(project.workspaces.first?.name == "reattach")
        #expect(harness.preferences.first?.workspaceNames == [key("ws-1"): "reattach"])
    }

    @Test("Saved layout restores tabs, splits with their sizes and the agent's session")
    func restore() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.tabState.newTab(.shell)
        let tab = project.tabState.newTab(.claude)
        project.tabState.split(.sideBySide, kind: .shell, in: tab)
        project.tabState.setSplitRatios([0.3], in: tab)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let session = try #require(pane.sessionID)
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: session, agentID: pane.agentID))
        let state = harness.store.stateKeeper.snapshot()
        #expect(state.windows.first?.projects.first?.workspaces.first?.tabs.count == 2)

        let again = Harness()
        again.appState.saved.withLock { value in
            var moved = state
            moved.windows[0].projects[0].root = again.root
            moved.windows[0].projects[0].workspaces[0].path = again.root
            value = moved
        }
        await again.store.start(launchDirectory: nil)
        let restored = try #require(again.store.appWindows.projects.first)
        #expect(restored.tabs.count == 2)
        let agent = restored.tabs.first { $0.agentPane != nil }
        #expect(agent?.orderedPanes.count == 2)
        #expect(agent?.tree?.ratios == [0.3])
        #expect(await eventually { agent?.agentPane?.command?.command?.contains("--resume \(session)") == true })
    }

    @Test("Saved settings are handed over before the saved windows come back")
    func settingsBeforeRestore() async throws {
        let harness = Harness()
        _ = await harness.open()
        let state = harness.store.stateKeeper.snapshot()

        let again = Harness()
        again.settings.current.withLock { $0.terminalFontSize = 17 }
        again.appState.saved.withLock { value in
            var moved = state
            moved.windows[0].projects[0].root = again.root
            value = moved
        }
        var seen: (fontSize: Double, windows: Int)?
        await again.store.start(launchDirectory: nil) {
            seen = (again.store.settings.terminalFontSize, again.store.appWindows.windows.count)
        }
        #expect(seen?.fontSize == 17)
        #expect(seen?.windows == 0)
        #expect(again.store.appWindows.windows.count == 1)
    }

    @Test("A project without saved tabs opens none, on open and at launch: the empty state offers shell or claude")
    func noSavedTabs() async throws {
        let harness = Harness()
        let project = await harness.open()
        #expect(project.tabs.isEmpty)
        let state = harness.store.stateKeeper.snapshot()
        #expect(state.windows.first?.projects.first?.workspaces.flatMap(\.tabs).isEmpty != false)

        let again = Harness()
        again.appState.saved.withLock { value in
            var moved = state
            moved.windows[0].projects[0].root = again.root
            value = moved
        }
        await again.store.start(launchDirectory: nil)
        let restored = try #require(again.store.appWindows.projects.first)
        #expect(restored.tabs.isEmpty)
        #expect(restored.activeTabID == nil)
        #expect(restored.viewState.mode == .workspaces)
    }

    @Test("Dragged sidebar and Git log sizes are saved, restored, and reset to the default")
    func panelSizes() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        harness.store.panels.resizeSidebar(to: 360)
        harness.store.panels.resizeGitLog(to: 200)
        let state = harness.store.stateKeeper.snapshot()
        #expect(state.panels == PanelSizes(sidebarWidth: 360, gitLogHeight: 200))

        let again = Harness()
        again.appState.saved.withLock { $0 = state }
        await again.store.start(launchDirectory: nil)
        #expect(again.store.panels.sidebarWidth == 360)
        #expect(again.store.panels.gitLogHeight == 200)

        again.store.panels.resizeSidebar(to: nil)
        #expect(again.store.stateKeeper.snapshot().panels == PanelSizes(gitLogHeight: 200))
    }

    @Test("Hidden branches of the Git log are saved and restored; shown again, they keep their dragged width")
    func gitTreeHidden() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        #expect(!harness.store.panels.gitTreeHidden)
        harness.store.panels.resizeGitTree(to: 240)
        harness.store.panels.hideGitTree(true)
        let state = harness.store.stateKeeper.snapshot()
        #expect(state.panels == PanelSizes(gitTreeWidth: 240, gitTreeHidden: true))

        let again = Harness()
        again.appState.saved.withLock { $0 = state }
        await again.store.start(launchDirectory: nil)
        #expect(again.store.panels.gitTreeHidden)

        again.store.panels.hideGitTree(false)
        #expect(again.store.stateKeeper.snapshot().panels == PanelSizes(gitTreeWidth: 240))
    }

    @Test("The dragged width of the Session screen's PROMPTS column is saved, restored, and reset to the default")
    func sessionPromptsWidth() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        harness.store.panels.resizeSessionPrompts(to: 420)
        let state = harness.store.stateKeeper.snapshot()
        #expect(state.panels == PanelSizes(sessionPromptsWidth: 420))

        let again = Harness()
        again.appState.saved.withLock { $0 = state }
        await again.store.start(launchDirectory: nil)
        #expect(again.store.panels.sessionPromptsWidth == 420)

        again.store.panels.resizeSessionPrompts(to: nil)
        #expect(again.store.stateKeeper.snapshot().panels == PanelSizes())
    }

    @Test("The share of a commit's files in the Git log details is saved, restored, and reset to the default")
    func commitFilesShare() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        harness.store.panels.resizeGitCommitFiles(to: 0.6)
        let state = harness.store.stateKeeper.snapshot()
        #expect(state.panels == PanelSizes(gitCommitFilesShare: 0.6))

        let again = Harness()
        again.appState.saved.withLock { $0 = state }
        await again.store.start(launchDirectory: nil)
        #expect(again.store.panels.gitCommitFilesShare == 0.6)

        again.store.panels.resizeGitCommitFiles(to: nil)
        #expect(again.store.stateKeeper.snapshot().panels == PanelSizes())
    }

    @Test("Dragged dialog sizes are saved by dialog, restored, and forgotten on reset")
    func dialogSizes() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let commit = DialogSize(width: 1240, height: 760)
        harness.store.panels.resizeDialog("commit", to: commit)
        harness.store.panels.resizeDialog("push", to: DialogSize(width: 900, height: 500))
        let state = harness.store.stateKeeper.snapshot()
        #expect(state.panels.dialogs.count == 2)

        let again = Harness()
        again.appState.saved.withLock { $0 = state }
        await again.store.start(launchDirectory: nil)
        #expect(again.store.panels.dialogSizes["commit"] == commit)

        again.store.panels.resizeDialog("push", to: nil)
        #expect(again.store.stateKeeper.snapshot().panels.dialogs == ["commit": commit])
    }
}

@MainActor
@Suite("Workspace names and races")
struct WorkspaceRaceTests {
    @Test("A branch name with nothing to keep is refused before git runs")
    func emptySlugRefused() async {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(NewWorkspaceRequest(branchName: "!!!", agent: .claude))
        #expect(project.workspaces.isEmpty)
        #expect(harness.worktrees.createdOptions.withLock { $0.isEmpty })
        #expect(project.creations.pending.isEmpty)
        guard case .failure = project.notice else {
            Issue.record("expected a notice")
            return
        }
    }

    @Test("A worktree in a subfolder of .worktrees is no workspace but still listed, under EXTERNAL")
    func nestedWorkspace() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["feat/login"]))
        let project = await harness.open()
        #expect(project.workspaces.isEmpty)
        #expect(project.externalWorktrees.map(\.folderName).contains("login"))
    }

    @Test("Two ⌘N in a row make two workspaces, never two on the same ws-N")
    func doubleNew() async {
        let harness = Harness()
        let project = await harness.open()
        async let first: Void = project.creations.newWorkspace(agent: .claude)
        async let second: Void = project.creations.newWorkspace(agent: .claude)
        _ = await (first, second)
        #expect(Set(harness.worktrees.createdOptions.withLock { $0.compactMap(\.name) }) == ["ws-1", "ws-2"])
        #expect(project.workspaces.count == 2)
    }

    @Test("A git refresh that read the list before a workspace was created does not drop it")
    func staleRefresh() async {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.beforeList.withLock { hook in
            hook = { await project.creations.newWorkspace(agent: .shell) }
        }
        await project.refreshGit()
        #expect(project.workspaces.map(\.folderName) == ["ws-1"])
        #expect(project.tabState.tab(for: project.workspaces[0]) != nil)
    }

    @Test("A git refresh that read the list before a workspace was removed does not bring it back")
    func staleRefreshAfterRemoval() async {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .shell)
        #expect(project.workspaces.map(\.folderName) == ["ws-1"])
        harness.worktrees.beforeList.withLock { hook in
            hook = {
                // A removal finishes while this refresh holds its list, and refreshes after it.
                harness.git.repository.withLock { $0.workspaces.removeAll() }
                project.watch.noteWorkspacesChanged()
                await project.refreshGit()
            }
        }
        await project.refreshGit()
        // Its tab keeps the row, as missing; the old list would have made it present again.
        #expect(project.workspaces.map(\.availability) == [.missing])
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

    @Test("A closed pane hands the focus to the nearest pane of its sibling, not the tab's first")
    @MainActor
    func focusAfterRemove() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        // a | (b / c)
        let tree = PaneTree.pane(a).inserting(b, beside: a, axis: .sideBySide).inserting(c, beside: b, axis: .stacked)
        #expect(tree.neighbor(of: c) == b)
        #expect(tree.neighbor(of: b) == c)
        #expect(tree.neighbor(of: a) == b)
        #expect(PaneTree.pane(a).neighbor(of: a) == nil)

        let tab = TabModel(workspacePath: URL(filePath: "/p/"))
        for id in [a, b, c] { tab.panes[id] = PaneModel(kind: .shell, directory: URL(filePath: "/p/")) }
        tab.tree = tree
        tab.focusedPaneID = c
        #expect(tab.remove(c))
        #expect(tab.focusedPaneID == b)
    }

    @Test("Ratios read and replace splits depth-first; missing values keep the old ones")
    func ratios() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let tree = PaneTree.pane(a).inserting(b, beside: a, axis: .sideBySide).inserting(c, beside: a, axis: .stacked)
        #expect(tree.ratios == [0.5, 0.5])
        let resized = tree.withRatios([0.3, 0.7])
        #expect(resized.ratios == [0.3, 0.7])
        #expect(resized.leaves == tree.leaves)
        #expect(tree.withRatios([0.25]).ratios == [0.25, 0.5])
        #expect(PaneTree.pane(a).withRatios([0.1]) == .pane(a))
    }

    @Test("The suggested name after a failed one counts up")
    func nextName() {
        #expect(WorkspaceCreation.nextName(after: "ws-4") == "ws-5")
        #expect(WorkspaceCreation.nextName(after: "ring-buffer") == "ring-buffer-2")
    }

    @Test("The card of a workspace of several repositories names what was typed, which its next name follows")
    func groupCardName() {
        func error(_ request: NewWorkspaceRequest) -> WorkspaceCreationError {
            WorkspaceCreationError(
                name: "ws-1",
                explanation: "",
                suggestedName: "refunds-2",
                agent: .claude,
                request: request
            )
        }
        let projects = [GroupProject(projectRoot: URL(filePath: "/tmp/ivroshe/api"))]
        let named = NewWorkspaceRequest(branchName: "Refunds", agent: .claude, projects: projects)
        #expect(error(named).shownName == "refunds")
        // Nothing typed: the folder's name, as the row would read.
        #expect(error(NewWorkspaceRequest(agent: .claude, projects: projects)).shownName == "ws-1")
        #expect(error(NewWorkspaceRequest(branchName: "refunds", agent: .claude)).shownName == "ws-1")
    }
}
