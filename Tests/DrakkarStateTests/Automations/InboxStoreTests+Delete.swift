import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

extension InboxStoreTests {
    // MARK: - Delete

    /// The files the test's Trash holds.
    private func trashed(_ fixture: AutomationsFixture) throws -> [String] {
        let trash = fixture.base.appending(path: "Trash", directoryHint: .isDirectory)
        return try FileManager.default.contentsOfDirectory(atPath: trash.path(percentEncoded: false))
    }

    /// Ends the turn of the agent of the task `title`, which frees its place.
    private func finish(_ title: String, in project: ProjectStore, _ fixture: AutomationsFixture) throws {
        let path = try #require(fixture.task(title)?.path)
        let workspace = try #require(project.workspace(at: URL(filePath: path, directoryHint: .isDirectory)))
        let pane = try #require(project.agentTab(of: workspace)?.agentPane)
        pane.isStarting = false
        pane.status = .done
        fixture.inbox.followStartedTasks()
    }

    @Test("Delete moves the item's file to the Trash at once and a read keeps it gone; Undo brings it back selected")
    func deleteAndUndo() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        fixture.inbox.screenOpened()
        let now = Date()
        let report = try fixture.item(.report(plan: [], startedTasks: []), title: "Logs", createdAt: now)
        let older = try fixture.item(.digest, title: "Top 5", createdAt: now - 60)
        await fixture.inbox.reload()
        #expect(fixture.inbox.selectedID == report.id)

        #expect(fixture.inbox.delete(report.id) == .deleted)
        #expect(fixture.inbox.item(report.id) == nil)
        #expect(fixture.inbox.selectedID == older.id)
        let deletion = try #require(fixture.deletion(of: report.id))
        #expect(deletion.title == "Logs")
        #expect(deletion.wasSelected)
        #expect(AutomationNotice.inboxDeleted(deletion).words == ("Deleted", "Logs"))
        #expect(fixture.app.canAct(on: .automation(.inboxDeleted(deletion))))
        await fixture.inbox.reload()
        #expect(fixture.inbox.item(report.id) == nil)
        #expect(fixture.folder.item(report.id) == nil)
        #expect(try trashed(fixture).contains { $0.hasSuffix("\(report.id.uuidString.lowercased()).json") })

        try await fixture.inbox.undoDelete(deletion)
        #expect(fixture.inbox.item(report.id) != nil)
        #expect(fixture.inbox.selectedID == report.id)
        #expect(!fixture.app.canAct(on: .automation(.inboxDeleted(deletion))))
        await fixture.inbox.reload()
        #expect(fixture.inbox.item(report.id) != nil)
        #expect(fixture.folder.item(report.id) != nil)
        #expect(try trashed(fixture).isEmpty)
        // Nothing is left to bring back a second time.
        await #expect(throws: InboxActionError.self) { try await fixture.inbox.undoDelete(deletion) }
    }

    @Test("Delete in Archive: Undo brings the item back to Archive, selected there")
    func deleteInArchive() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        fixture.inbox.screenOpened()
        let report = try fixture.item(.report(plan: [], startedTasks: []), title: "Logs")
        await fixture.inbox.reload()
        fixture.inbox.archive(report.id)
        fixture.inbox.setView(.archive)
        #expect(fixture.inbox.selectedID == report.id)

        #expect(fixture.inbox.delete(report.id) == .deleted)
        #expect(fixture.inbox.visibleItems.isEmpty)
        let deletion = try #require(fixture.deletion(of: report.id))
        #expect(deletion.list == .archive)
        fixture.inbox.setView(.inbox)

        try await fixture.inbox.undoDelete(deletion)
        #expect(fixture.inbox.view == .archive)
        #expect(fixture.inbox.selectedID == report.id)
        #expect(fixture.inbox.item(report.id)?.archivedAt != nil)
    }

    @Test("Delete of a task in the queue takes it out; Undo puts it back, and it starts once a place frees")
    func deleteQueuedTask() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let (_, run) = try await fixture.taskAutomation(limit: 1)
        try await fixture.askInTurn(["One", "Two"], run: run.id)
        #expect(await eventually { fixture.task("One")?.path != nil })
        let queued = try #require(fixture.taskCard("Two"))
        #expect(fixture.inbox.queue == [queued.id])

        // A task that waits runs no agent: nothing to ask.
        #expect(fixture.inbox.delete(queued.id) == .deleted)
        #expect(fixture.inbox.queue.isEmpty)
        #expect(fixture.inbox.item(queued.id) == nil)
        let deletion = try #require(fixture.deletion(of: queued.id))
        #expect(deletion.queuePlace == 0)

        try await fixture.inbox.undoDelete(deletion)
        #expect(fixture.inbox.queue == [queued.id])
        #expect(fixture.task("Two")?.status == .queued)
        #expect(fixture.inbox.queueWait(of: try #require(fixture.taskCard("Two")))?.limit == 1)

        try finish("One", in: project, fixture)
        #expect(await eventually { fixture.task("Two")?.path != nil })
    }

    @Test("Delete of a running task asks first; confirmed, its agent is ended and its place goes to the next task")
    func deleteRunningTask() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let (_, run) = try await fixture.taskAutomation(limit: 1)
        try await fixture.askInTurn(["One", "Two"], run: run.id)
        #expect(await eventually { fixture.task("One")?.path != nil })
        let running = try #require(fixture.taskCard("One"))
        let path = try #require(fixture.task("One")?.path)
        let workspace = try #require(project.workspace(at: URL(filePath: path, directoryHint: .isDirectory)))
        #expect(project.tabState.tab(for: workspace)?.agentPane != nil)

        #expect(fixture.inbox.delete(running.id) == .asksFirst)
        #expect(fixture.inbox.item(running.id) != nil)
        #expect(project.tabState.tab(for: workspace)?.agentPane != nil)
        #expect(fixture.task("Two")?.status == .queued)
        #expect(fixture.deletion(of: running.id) == nil)

        #expect(fixture.inbox.delete(running.id, confirmed: true) == .deleted)
        #expect(fixture.inbox.item(running.id) == nil)
        #expect(project.tabState.tab(for: workspace) == nil)
        #expect(project.workspace(at: workspace.path) != nil)
        #expect(await eventually { fixture.task("Two")?.path != nil })

        // Brought back, its agent stays ended: the card holds no place.
        try await fixture.inbox.undoDelete(try #require(fixture.deletion(of: running.id)))
        #expect(fixture.task("One")?.status == .done)
        #expect(fixture.inbox.runningTasks(of: running.automationID).map(\.task.title) == ["Two"])
    }

    /// The workspace of a task with a shell tab shown in front of its agent's tab and a shell split beside the agent.
    private struct ShellsBesideAgent {
        let workspace: WorkspaceModel
        let agentTab: TabModel
        let shellTab: TabModel
        let split: PaneModel
    }

    /// Opens a shell tab in the workspace of the task `title`, first in the strip and shown last, and splits a shell
    /// beside its agent.
    private func shells(
        besideAgentOf title: String,
        in project: ProjectStore,
        _ fixture: AutomationsFixture
    ) throws -> ShellsBesideAgent {
        let path = try #require(fixture.task(title)?.path)
        let workspace = try #require(project.workspace(at: URL(filePath: path, directoryHint: .isDirectory)))
        let agentTab = try #require(project.tabState.tab(for: workspace))
        project.tabState.activate(agentTab)
        let split = try #require(project.tabState.split(.sideBySide, kind: .shell, in: agentTab))
        project.tabState.openShell(in: workspace)
        let shellTab = try #require(project.tabs(for: workspace).first { $0 !== agentTab })
        project.tabState.moveTab(shellTab, to: try #require(project.openTabs.firstIndex { $0 === agentTab }))
        project.tabState.activate(shellTab)
        #expect(project.tabs(for: workspace).map(\.id) == [shellTab.id, agentTab.id])
        #expect(project.tabState.tab(for: workspace) === shellTab)
        return ShellsBesideAgent(workspace: workspace, agentTab: agentTab, shellTab: shellTab, split: split)
    }

    @Test("A task's card follows its agent in a tab its workspace does not show")
    func followsAgentBehindShellTab() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let (_, run) = try await fixture.taskAutomation(limit: 1)
        try await fixture.askInTurn(["One", "Two"], run: run.id)
        #expect(await eventually { fixture.task("One")?.path != nil })
        _ = try shells(besideAgentOf: "One", in: project, fixture)

        try finish("One", in: project, fixture)
        #expect(fixture.task("One")?.status == .done)
        #expect(await eventually { fixture.task("Two")?.path != nil })
    }

    @Test("Delete of a running task whose agent is behind a shell tab stops that agent, and only then frees its place")
    func deleteRunningTaskBehindShellTab() async throws {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let (_, run) = try await fixture.taskAutomation(limit: 1)
        try await fixture.askInTurn(["One", "Two"], run: run.id)
        #expect(await eventually { fixture.task("One")?.path != nil })
        let running = try #require(fixture.taskCard("One"))
        let opened = try shells(besideAgentOf: "One", in: project, fixture)
        let (workspace, agentTab) = (opened.workspace, opened.agentTab)
        let agent = try #require(agentTab.agentPane)

        #expect(fixture.inbox.delete(running.id) == .asksFirst)
        #expect(agentTab.agentPane === agent)
        #expect(fixture.task("Two")?.status == .queued)

        #expect(fixture.inbox.delete(running.id, confirmed: true) == .deleted)
        #expect(project.tabs(for: workspace).allSatisfy { $0.agentPane == nil })
        // The terminals the user opened stay.
        #expect(project.tabs(for: workspace).map(\.id) == [opened.shellTab.id, agentTab.id])
        #expect(agentTab.orderedPanes.map(\.id) == [opened.split.id])
        #expect(await eventually { fixture.task("Two")?.path != nil })
    }

    @Test("Delete of a task while its project opens: no workspace is made for it, and its place goes to the next task")
    func deleteTaskWhileItsProjectOpens() async throws {
        let fixture = try AutomationsFixture()
        let (_, run) = try await fixture.taskAutomation(limit: 1)
        // The project is not open yet: the start of the task waits in its load.
        fixture.harness.inventory.slowRead.holdNext()
        try await fixture.askInTurn(["One", "Two"], run: run.id)
        #expect(await eventually { fixture.harness.inventory.slowRead.isHolding })
        let starting = try #require(fixture.taskCard("One"))
        #expect(fixture.task("One")?.status == .working)
        #expect(fixture.task("One")?.path == nil)
        #expect(fixture.task("Two")?.status == .queued)

        #expect(fixture.inbox.delete(starting.id) == .asksFirst)
        #expect(fixture.inbox.delete(starting.id, confirmed: true) == .deleted)
        fixture.harness.inventory.slowRead.release()

        #expect(await eventually { fixture.task("Two")?.path != nil })
        #expect(fixture.inbox.endingTasks.isEmpty)
        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        let path = try #require(fixture.task("Two")?.path)
        #expect(project.workspaces.map { $0.path.path(percentEncoded: false) } == [path])
    }

    @Test("Delete of a task while its automation is checked: its project does not open, and its place frees")
    func deleteTaskWhileItsAutomationIsChecked() async throws {
        let fixture = try AutomationsFixture()
        let (_, run) = try await fixture.taskAutomation(limit: 1)
        fixture.heldCheck.holdNext(after: 1)
        try await fixture.askInTurn(["One"], run: run.id)
        #expect(await eventually { fixture.heldCheck.isHolding })
        let starting = try #require(fixture.taskCard("One"))
        #expect(fixture.task("One")?.status == .working)

        #expect(fixture.inbox.delete(starting.id, confirmed: true) == .deleted)
        fixture.heldCheck.release()
        #expect(await eventually { fixture.inbox.endingTasks.isEmpty })
        #expect(fixture.app.appWindows.project(at: fixture.harness.root) == nil)

        // Its place is free: the next task starts.
        try await fixture.askInTurn(["Two"], run: run.id)
        #expect(await eventually { fixture.task("Two")?.path != nil })
        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        let path = try #require(fixture.task("Two")?.path)
        #expect(project.workspaces.map { $0.path.path(percentEncoded: false) } == [path])
    }
}
