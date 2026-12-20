import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The tasks' links and sessions in main, on fake git.
@MainActor
@Suite("Backlog links", .hangGuard)
struct BacklogLinksTests {
    private static let title = "Git log keeps the old branch after checkout in a workspace"

    /// The project's backlog, read, with one bug in Todo.
    private func backlog(of project: ProjectStore) async throws -> BacklogStore {
        let backlog = try #require(project.rootBacklog)
        await backlog.load()
        try backlog.add(title: Self.title, body: "Steps in `GitLog.swift:12`.", label: .bug)
        return backlog
    }

    @Test("A workspace gone from the list without a Delete leaves its task alone, and holds it no longer")
    func missingWorkspaceKeepsTask() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix"]))
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        let workspace = try #require(project.workspaces.first)
        try backlog.take(1, link: project.backlogLink(of: workspace))
        harness.git.repository.withLock { $0.workspaces.removeAll() }
        await project.refreshGit()
        #expect(project.workspaces.isEmpty)
        let task = try #require(backlog.task(1))
        #expect(task.status == .inProgress)
        #expect(
            task.link
                == .workspace(BacklogWorkspace(path: PathKey.normalized(workspace.path), branch: workspace.branch))
        )
        #expect(!backlog.isHeld(task))
        try backlog.move(1, to: .todo)
    }

    @Test("A task in main follows its agent's pane: Go to session shows it, a closed pane is a closed session")
    func sessionInMain() async throws {
        let harness = Harness()
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        let tab = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)
        project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        try backlog.take(1, link: project.backlogLink(of: pane))
        let task = try #require(backlog.task(1))
        #expect(!backlog.isHeld(task))
        #expect(project.backlogPane(of: task) === pane)
        project.goToBacklogSession(of: task)
        #expect(project.activeTabID == tab.id)
        project.tabState.close(tab, answer: .stop)
        #expect(project.backlogPane(of: task) == nil)
    }

    @Test("A task in main finds its agent's pane restored on launch under a new id by the session")
    func sessionRestoredInMain() async throws {
        let harness = Harness()
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)
        let tab = project.tabState.addTab(in: project.main.path, kind: .claude, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        pane.sessionID = "cc54ee7f"
        try backlog.take(1, link: .mainSession(paneID: UUID(), sessionID: "cc54ee7f"))
        let task = try #require(backlog.task(1))
        #expect(project.backlogPane(of: task) === pane)
        project.goToBacklogSession(of: task)
        #expect(project.activeTabID == tab.id)
        pane.sessionID = "other"
        #expect(project.backlogPane(of: task) == nil)
    }

    @Test("A task in main follows its agent's /clear onto the new session")
    func sessionClearedInMain() async throws {
        let harness = Harness()
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        let tab = project.tabState.addTab(in: project.main.path, kind: .claude, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        let (first, second) = ("3b7d4fb2-cef0-4d04-8f28-a0b1c2d3e4f5", "4c8e50c3-d0f1-4e15-9a39-b1c2d3e4f5a6")
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: first, agentID: pane.agentID))
        try backlog.take(1, link: project.backlogLink(of: pane))
        harness.store.handle(
            ClaudeHookEvent(name: .sessionEnd, sessionID: first, agentID: pane.agentID, reason: "clear")
        )
        harness.store.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: second, agentID: pane.agentID, source: "clear")
        )
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: second, agentID: pane.agentID))
        #expect(backlog.task(1)?.link == .mainSession(paneID: pane.id, sessionID: second))
    }

    @Test("A plain folder has a backlog that works")
    func plainFolder() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        #expect(!project.repository.hasRepositories)
        #expect(backlog.task(1)?.status == .todo)
        try backlog.move(1, to: .done)
        #expect(backlog.task(1)?.status == .done)
    }
}
