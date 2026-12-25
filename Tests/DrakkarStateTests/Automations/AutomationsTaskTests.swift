import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

/// A project folder with a setup from the repository, not allowed yet.
private func folderWithSetup() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "drakkar-task-setup-\(UUID().uuidString)", directoryHint: .isDirectory)
    let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"setup": "make up"}"#.utf8).write(to: folder.appending(path: "workspace.json"))
    return root
}

@Suite("The tasks automations start", .serialized)
@MainActor
struct AutomationsTaskTests {
    private func startedTasks(_ fixture: AutomationsFixture) -> [InboxStartedTask] {
        fixture.inbox.items.compactMap { item in
            if case .started(let task) = item.kind { return task }
            return nil
        }
    }

    private func count(_ status: InboxStartedTask.Status, _ fixture: AutomationsFixture) -> Int {
        startedTasks(fixture).count { $0.status == status }
    }

    @Test("Each task gets a started card and a workspace; a 4th waits on its card and starts when a place frees")
    func startedAndQueue() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let (_, run) = try await fixture.taskAutomation()
        for title in ["One", "Two", "Three", "Four"] { try fixture.askForTask(title, run: run.id) }
        await fixture.inbox.takeRequests()

        #expect(fixture.requests.pending().isEmpty)
        #expect(await eventually { startedTasks(fixture).filter { $0.path != nil }.count == 3 })
        #expect(project.workspaces.count == 3)
        #expect(count(.queued, fixture) == 1)
        #expect(count(.working, fixture) == 3)
        let queued = try #require(startedTasks(fixture).first { $0.status == .queued })
        #expect(queued.workspace == nil)
        #expect(fixture.inbox.tasks(startedBy: run.id).count == 4)
        // No agent's pane stands behind them.
        #expect(project.workspaces.allSatisfy { $0.record.createdBy == .agent })
        #expect(fixture.harness.worktrees.createdOptions.withLock { $0.count } == 3)

        let finished = try #require(project.workspaces.first)
        let pane = try #require(project.tabState.tab(for: finished)?.agentPane)
        pane.isStarting = false
        pane.status = .done
        fixture.inbox.followStartedTasks()
        #expect(await eventually { startedTasks(fixture).filter { $0.path != nil }.count == 4 })
        #expect(count(.done, fixture) == 1)
        #expect(count(.queued, fixture) == 0)
        #expect(project.workspaces.count == 4)
    }

    // MARK: - Tasks at once

    private func hasWorkspace(_ title: String, _ fixture: AutomationsFixture) -> Bool {
        fixture.task(title)?.path != nil
    }

    @Test("The limit is each automation's own: with 1 at once, A2 waits behind A1 while B1 of another starts")
    func limitByAutomation() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let (first, runA) = try await fixture.taskAutomation("Logs A", limit: 1)
        let (_, runB) = try await fixture.taskAutomation("Logs B", limit: 1)
        try await fixture.askInTurn(["A1", "A2"], run: runA.id)
        try await fixture.askInTurn(["B1"], run: runB.id)

        #expect(await eventually { hasWorkspace("A1", fixture) && hasWorkspace("B1", fixture) })
        #expect(fixture.task("A2")?.status == .queued)
        #expect(project.workspaces.count == 2)
        let a = try #require(first.automation?.id)
        #expect(fixture.inbox.taskLimit(of: a) == 1)
        let queued = try #require(fixture.taskCard("A2"))
        let wait = try #require(fixture.inbox.queueWait(of: queued))
        #expect(wait.limit == 1)
        #expect(wait.running.map(\.task.title) == ["A1"])
        #expect(fixture.inbox.queueWait(of: try #require(fixture.taskCard("A1"))) == nil)
        fixture.inbox.showTaskLimit(of: queued)
        #expect(fixture.automations.automationToShow == AutomationShowRequest(automation: a, page: .general))
    }

    @Test("An agent saved tasks_at_once 10 and it waits for Allow: the limit stays the allowed one")
    func limitWaitingForAllow() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let (entry, run) = try await fixture.taskAutomation("Logs A", limit: 1)
        try await fixture.askInTurn(["A1", "A2"], run: run.id)
        #expect(await eventually { hasWorkspace("A1", fixture) })

        var raised = try #require(entry.automation)
        raised.tasksAtOnce = 10
        // As an agent's save writes it: no form showed it, so it waits for Allow.
        let store = try #require(fixture.automations.services?.store)
        let saved = try await store.edit(entry.slug, shown: nil, edits: [.settings(raised)])
        #expect(saved.allowRequest != nil)
        #expect(saved.automation?.tasksAtOnce == 10)
        await fixture.automations.refresh()

        let id = try #require(entry.automation?.id)
        #expect(fixture.inbox.taskLimit(of: id) == 1)
        #expect(fixture.task("A2")?.status == .queued)
        // After a restart the allowed version is not known: no more than the default.
        fixture.inbox.allowedTaskLimits = [:]
        #expect(fixture.inbox.taskLimit(of: id) == Automation.defaultTasksAtOnce)
    }

    @Test("The limit raised in Settings from 1 to 2 starts the task that waits at once")
    func limitRaised() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let (entry, run) = try await fixture.taskAutomation("Logs A", limit: 1)
        try await fixture.askInTurn(["A1", "A2"], run: run.id)
        #expect(await eventually { hasWorkspace("A1", fixture) })
        #expect(fixture.task("A2")?.status == .queued)

        var raised = try #require(entry.automation)
        raised.tasksAtOnce = 2
        let shown = try #require(fixture.automations.entry(slug: entry.slug))
        let saved = try await fixture.automations.edit(entry.slug, shown: shown.hash, edits: [.settings(raised)])
        #expect(saved.status == .runnable)

        #expect(await eventually { hasWorkspace("A2", fixture) })
        #expect(fixture.task("A1")?.status == .working)
    }

    @Test("The end of a usage limit leaves a task working and its place taken; Esc's idle frees it as before")
    func limitResetKeepsPlace() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let (_, run) = try await fixture.taskAutomation()
        for title in ["One", "Two", "Three", "Four"] { try fixture.askForTask(title, run: run.id) }
        await fixture.inbox.takeRequests()
        #expect(await eventually { startedTasks(fixture).filter { $0.path != nil }.count == 3 })
        let pane = try #require(project.workspaces.first.flatMap { project.tabState.tab(for: $0)?.agentPane })
        pane.isStarting = false
        // Hooks of another session would not reach the pane.
        #expect(await eventually { pane.sessionID != nil })
        fixture.harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        fixture.inbox.followStartedTasks()
        #expect(count(.working, fixture) == 3)

        pane.status = .limit(resetsAt: Date())
        fixture.inbox.followStartedTasks()
        pane.endLimit()
        fixture.inbox.followStartedTasks()
        #expect(count(.working, fixture) == 3)
        #expect(count(.queued, fixture) == 1)

        // Esc after the agent worked again: the place goes to the next task.
        fixture.harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(!pane.limitEnded)
        pane.status = .idle
        fixture.inbox.followStartedTasks()
        #expect(await eventually { count(.queued, fixture) == 0 })
        #expect(count(.done, fixture) == 1)
    }

    @Test("The card follows the agent: working, needs you, done; a workspace that went away is done")
    func followsAgent() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let (_, run) = try await fixture.taskAutomation()
        try fixture.askForTask("One", run: run.id)
        await fixture.inbox.takeRequests()
        #expect(await eventually { startedTasks(fixture).first?.path != nil })
        let workspace = try #require(project.workspaces.first)
        let pane = try #require(project.tabState.tab(for: workspace)?.agentPane)
        pane.isStarting = false

        pane.status = .working
        fixture.inbox.followStartedTasks()
        #expect(startedTasks(fixture).first?.status == .working)
        // A task read that works asks nothing; once it needs the user it asks again.
        let card = try #require(fixture.inbox.items.first { if case .started = $0.kind { true } else { false } })
        fixture.inbox.markSeen(card.id)
        #expect(!fixture.inbox.isAsking(try #require(fixture.inbox.item(card.id))))
        pane.status = .needsYou
        fixture.inbox.followStartedTasks()
        #expect(startedTasks(fixture).first?.status == .needsYou)
        #expect(fixture.inbox.isAsking(try #require(fixture.inbox.item(card.id))))
        #expect(fixture.inbox.railDot == InboxRailDot(status: .needsYou, isUnseen: false))
        pane.status = .done
        fixture.inbox.followStartedTasks()
        #expect(startedTasks(fixture).first?.status == .done)

        // At the usage limit the task is not over: the card keeps its status and the place stays taken.
        pane.status = .working
        fixture.inbox.followStartedTasks()
        pane.status = .limit(resetsAt: nil)
        fixture.inbox.followStartedTasks()
        #expect(startedTasks(fixture).first?.status == .working)
        pane.status = .done
        fixture.inbox.followStartedTasks()
        #expect(startedTasks(fixture).first?.status == .done)

        // Written through, in order, and a later read keeps it.
        await fixture.inbox.reload()
        #expect(startedTasks(fixture).first?.status == .done)
    }

    @Test("A project not open opens without focus: no window comes forward and the window keeps what it shows")
    func opensWithoutFocus() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        // Without git's answer each folder opens as itself: here, another project in the first window.
        fixture.harness.git.failsRepositoryCheck.withLock { $0 = true }
        let other = fixture.base.appending(path: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let shown = await fixture.app.opened(other)
        let window = try #require(fixture.app.appWindows.window(of: shown))
        fixture.app.appWindows.focusHandled()

        let (_, run) = try await fixture.taskAutomation()
        try fixture.askForTask("One", run: run.id)
        await fixture.inbox.takeRequests()
        #expect(await eventually { fixture.app.appWindows.project(at: fixture.harness.root) != nil })
        #expect(await eventually { startedTasks(fixture).first?.path != nil || fixture.inbox.items.first != nil })
        #expect(window.selectedProject === shown)
        #expect(fixture.app.appWindows.windowToFocus == nil)
        #expect(fixture.app.appWindows.windows.count == 1)
    }

    @Test("Agents can't create workspaces: the request is refused with the reason and no workspace is made")
    func settingOff() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        var settings = fixture.app.settings
        settings.agentsCanCreateWorkspaces = false
        await fixture.app.appSettings.save(settings)
        let (_, run) = try await fixture.taskAutomation()
        try fixture.askForTask("One", run: run.id)
        await fixture.inbox.takeRequests()

        #expect(project.workspaces.isEmpty)
        #expect(fixture.harness.worktrees.createdOptions.withLock { $0.isEmpty })
        let item = try #require(fixture.inbox.items.first)
        guard case .failure(let reason, _, _) = item.kind else {
            Issue.record("Expected a failure, got \(item.kind)")
            return
        }
        #expect(reason.contains("Agents can't create workspaces"))
        #expect(item.title == "Can't start: One")
    }

    @Test("A setting turned off while a task waits in the queue stops it too")
    func settingOffInQueue() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let (_, run) = try await fixture.taskAutomation()
        for title in ["One", "Two", "Three", "Four"] { try fixture.askForTask(title, run: run.id) }
        await fixture.inbox.takeRequests()
        #expect(await eventually { startedTasks(fixture).filter { $0.path != nil }.count == 3 })

        var settings = fixture.app.settings
        settings.agentsCanCreateWorkspaces = false
        await fixture.app.appSettings.save(settings)
        let pane = try #require(project.workspaces.first.flatMap { project.tabState.tab(for: $0)?.agentPane })
        pane.isStarting = false
        pane.status = .done
        fixture.inbox.followStartedTasks()
        #expect(await eventually { startedTasks(fixture).count == 3 })
        #expect(project.workspaces.count == 3)
    }

    @Test("Setup not allowed: the task fails with the reason, no worktree is made, Run again starts it once allowed")
    func setupNotAllowed() async throws {
        let fixture = try AutomationsFixture(root: try folderWithSetup())
        let project = await fixture.harness.open()
        let (_, run) = try await fixture.taskAutomation()
        try fixture.askForTask("One", run: run.id)
        await fixture.inbox.takeRequests()

        let name = project.project.name
        let title = "Can't start: the setup of \(name) is not allowed"
        #expect(await eventually { fixture.inbox.items.first?.title == title })
        let item = try #require(fixture.inbox.items.first)
        guard case .failure = item.kind else {
            Issue.record("Expected a failure, got \(item.kind)")
            return
        }
        #expect(item.taskRequest?.setupNotAllowedIn == project.project.root.path(percentEncoded: false))
        #expect(project.workspaces.isEmpty)
        #expect(fixture.harness.worktrees.createdOptions.withLock { $0.isEmpty })
        #expect(project.setups.approvals.isEmpty)
        #expect(fixture.inbox.railDot?.status == .error)

        // Still not allowed: it fails the same way.
        #expect(await fixture.inbox.runAgain(item.id) == .sent)
        #expect(await eventually { fixture.inbox.items.first?.title == item.title })
        #expect(project.workspaces.isEmpty)

        let commands = try #require(project.settings.snapshot().approvable)
        var preferences = fixture.app.preferences.preferences(for: project.project.root)
        preferences.approvedCommands.append(commands)
        fixture.app.preferences.remember(preferences)
        #expect(await fixture.inbox.runAgain(item.id) == .sent)
        #expect(await eventually { !project.workspaces.isEmpty })
        #expect(await eventually { startedTasks(fixture).first?.path != nil })
        #expect(fixture.inbox.items.first?.title == "One")
    }

    @Test("A request from no run of an automation, or one whose automation changed, starts nothing")
    func untrustedRequests() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        try fixture.askForTask("Forged", run: UUID())
        await fixture.inbox.takeRequests()
        #expect(await eventually { fixture.requests.pending().isEmpty })
        #expect(fixture.inbox.items.isEmpty)

        let (entry, run) = try await fixture.taskAutomation()
        try fixture.changeFromOutside(entry)
        try fixture.askForTask("After the change", run: run.id)
        await fixture.inbox.takeRequests()
        #expect(await eventually { !fixture.inbox.items.isEmpty })
        #expect(project.workspaces.isEmpty)
        guard case .failure(let reason, _, _)? = fixture.inbox.items.first?.kind else {
            Issue.record("Expected a failure")
            return
        }
        #expect(reason.contains("waits for Allow"))
    }

    @Test("An automation without the tool on is refused")
    func toolOff() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let entry = try await fixture.create(projectPath: fixture.harness.root.path(percentEncoded: false))
        let id = try #require(entry.automation?.id)
        let run = AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: Date())
        try fixture.runs.write(run)
        try fixture.askForTask("One", run: run.id)
        await fixture.inbox.takeRequests()
        #expect(project.workspaces.isEmpty)
        #expect(startedTasks(fixture).isEmpty)
    }

    @Test("A taken name gets a number: nobody is there to pick another")
    func takenName() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let (_, run) = try await fixture.taskAutomation()
        // The name of the main checkout in Drakkar's tools, which no workspace can have.
        try fixture.askForTask("Main", run: run.id)
        await fixture.inbox.takeRequests()
        #expect(await eventually { startedTasks(fixture).first?.path != nil })
        #expect(startedTasks(fixture).first?.workspace == "main-2")
        #expect(project.workspaces.count == 1)
    }

    @Test("What a Drakkar that quit left in the queue comes back as a failure with Run again")
    func leftBehindAfterQuit() async throws {
        let fixture = try AutomationsFixture()
        let id = UUID()
        let item = InboxItem(
            id: UUID(),
            automationID: id,
            automationName: "Morning logs",
            createdAt: Date(),
            title: "One",
            kind: .started(InboxStartedTask(title: "One", status: .queued)),
            taskRequest: InboxTaskRequest(title: "One", prompt: "Do", runID: UUID())
        )
        try fixture.folder.write(item)
        let project = await fixture.harness.open()
        #expect(project.workspaces.isEmpty)
        let failed = try #require(fixture.inbox.item(item.id))
        guard case .failure(let reason, _, _) = failed.kind else {
            Issue.record("Expected a failure, got \(failed.kind)")
            return
        }
        #expect(reason.contains("quit"))
    }

    @Test("A click on the program's banner shows the item, or the automation for X changed")
    func bannerClick() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        let item = try fixture.item(.digest)
        await fixture.inbox.reload()

        fixture.app.open(BannerNotification.Activation(tabID: nil, notice: item.id))
        #expect(fixture.inbox.itemToShow == item.id)
        fixture.inbox.showHandled()
        fixture.app.open(BannerNotification.Activation(tabID: nil, notice: id))
        #expect(fixture.automations.automationToShow?.automation == id)

        // The same through the request a live copy of the program writes.
        try fixture.requests.submit(.showItem(item.id), now: Date())
        await fixture.inbox.takeRequests()
        #expect(fixture.inbox.itemToShow == item.id)
        #expect(fixture.requests.pending().isEmpty)

        // An item the window has not read yet is looked for on the host; an id of nothing falls to the history.
        fixture.inbox.showHandled()
        let unread = try fixture.item(.digest, title: "Unread")
        #expect(await fixture.inbox.showFromBanner(unread.id))
        #expect(fixture.inbox.itemToShow == unread.id)
        fixture.inbox.showHandled()
        #expect(await fixture.inbox.showFromBanner(UUID()) == false)
        #expect(fixture.inbox.itemToShow == nil)
    }

    @Test("A task deleted while its setup waits for Allow: no answer starts its setup or agent, and its place frees")
    func deletedWhileSetupWaitsForAllow() async throws {
        let fixture = try AutomationsFixture(root: try folderWithSetup())
        let project = await fixture.harness.open()
        let commands = try #require(project.settings.snapshot().approvable)
        var preferences = fixture.app.preferences.preferences(for: project.project.root)
        preferences.approvedCommands.append(commands)
        fixture.app.preferences.remember(preferences)
        var changed = commands
        changed.setup = "make up && make seed"
        fixture.harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: "make up && make seed", commands: changed)
        }
        let (_, run) = try await fixture.taskAutomation(limit: 1)
        try await fixture.askInTurn(["One", "Two"], run: run.id)
        #expect(await eventually { fixture.task("One")?.path != nil })
        let card = try #require(fixture.taskCard("One"))
        let path = try #require(fixture.task("One")?.path)
        let workspace = try #require(project.workspace(at: URL(filePath: path, directoryHint: .isDirectory)))
        #expect(project.creations.agentStage(of: workspace) == .waitingForSetupApproval)
        let hash = try #require(project.setups.approval).hash
        fixture.harness.worktrees.createSetup.withLock { $0 = nil }

        #expect(fixture.inbox.delete(card.id) == .asksFirst)
        #expect(fixture.inbox.delete(card.id, confirmed: true) == .deleted)
        #expect(await eventually { fixture.task("Two")?.path != nil })
        #expect(fixture.inbox.endingTasks.isEmpty)
        #expect(project.setups.approvals.isEmpty)

        // An answer sent from the question as it was shown.
        await project.setups.approveSetup(hash: hash)
        #expect(project.tabState.tab(for: workspace) == nil)
        let key = PathKey.normalized(workspace.path)
        #expect(!fixture.harness.worktrees.setupRuns.withLock { $0.map(PathKey.normalized) }.contains(key))
    }

    @Test("A task deleted after its setup failed: Run again runs the setup, and the agent it starts has not its prompt")
    func deletedAfterSetupFailed() async throws {
        let fixture = try AutomationsFixture(root: try folderWithSetup())
        let project = await fixture.harness.open()
        let commands = try #require(project.settings.snapshot().approvable)
        var preferences = fixture.app.preferences.preferences(for: project.project.root)
        preferences.approvedCommands.append(commands)
        fixture.app.preferences.remember(preferences)
        fixture.harness.worktrees.createSetup.withLock { $0 = .couldNotStart(reason: "make: not found") }
        let (_, run) = try await fixture.taskAutomation(limit: 1)
        try await fixture.askInTurn(["One"], run: run.id)
        #expect(await eventually { fixture.task("One")?.path != nil })
        let card = try #require(fixture.taskCard("One"))
        let path = try #require(fixture.task("One")?.path)
        let workspace = try #require(project.workspace(at: URL(filePath: path, directoryHint: .isDirectory)))
        #expect(project.creations.agentStage(of: workspace) == .setupFailed)
        #expect(project.agentTab(of: workspace) == nil)

        #expect(fixture.inbox.delete(card.id, confirmed: true) == .deleted)
        #expect(fixture.inbox.endingTasks.isEmpty)
        let key = PathKey.normalized(workspace.path)
        #expect(project.creations.agentTasks[key] == nil)

        // Run again is the strip's: the setup, then the agent; the deleted task's prompt is not sent to it.
        await project.setups.runFailedSetupAgain(in: workspace.path)
        #expect(fixture.harness.worktrees.setupRuns.withLock { $0.map(PathKey.normalized) }.contains(key))
        #expect(project.creations.agentStage(of: workspace) == .agentStarted)
        let agent = try #require(project.agentTab(of: workspace)?.agentPane)
        #expect(!agent.startsWithPrompt)
        #expect(fixture.inbox.endingTasks.isEmpty)
    }
}
