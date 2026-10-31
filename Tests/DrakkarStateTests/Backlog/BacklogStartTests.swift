import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Start agent, the tasks' links and sessions in main, on fake git.
@MainActor
@Suite("Backlog start and links", .timeLimit(.minutes(1)))
struct BacklogStartTests {
    private static let title = "Git log keeps the old branch after checkout in a workspace"

    /// The project's backlog, read, with one bug in Todo.
    private func backlog(of project: ProjectStore) async throws -> BacklogStore {
        let backlog = try #require(project.rootBacklog)
        await backlog.load()
        try backlog.add(title: Self.title, body: "Steps in `GitLog.swift:12`.", label: .bug)
        return backlog
    }

    private func created(_ harness: Harness) -> [WorkspaceOptions] {
        harness.worktrees.createdOptions.withLock { $0 }
    }

    @Test("Start agent makes fix/git-log-keeps from main with the agent and the task, and puts the task in progress")
    func startsInProgress() async throws {
        let harness = Harness()
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        await project.startAgent(onBacklogTask: 1)
        let options = try #require(created(harness).first)
        #expect(options.branch == "fix/git-log-keeps")
        #expect(options.base == "main")
        #expect(options.task == "\(Self.title)\n\nSteps in `GitLog.swift:12`.")
        #expect(options.createdBy == .user)
        let workspace = try #require(project.workspaces.first)
        let task = try #require(backlog.task(1))
        #expect(task.status == .inProgress)
        #expect(task.link == project.backlogLink(of: workspace))
        #expect(project.backlogWorkspace(of: task) === workspace)
        #expect(backlog.isHeld(task))
        #expect(backlog.starting.isEmpty)
        #expect(project.backlogStartRefusal(of: task) == .inProgress)
    }

    @Test("A second Start while the workspace is made does nothing")
    func secondStartWaits() async throws {
        let harness = Harness()
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        let during = Mutex<BacklogStartRefusal?>(nil)
        harness.worktrees.duringCreate.withLock { hook in
            hook = {
                let task = backlog.task(1)
                during.withLock { $0 = task.flatMap(project.backlogStartRefusal(of:)) }
                await project.startAgent(onBacklogTask: 1)
            }
        }
        await project.startAgent(onBacklogTask: 1)
        #expect(during.withLock { $0 } == .starting)
        #expect(created(harness).count == 1)
        #expect(backlog.task(1)?.status == .inProgress)
    }

    @Test("A creation that fails leaves the task in Todo and shows why, as New workspace does")
    func failureStaysTodo() async throws {
        let harness = Harness()
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        harness.worktrees.nextError.withLock {
            $0 = .git(.commandFailed(command: "worktree add", status: 1, message: "post-checkout: refused"))
        }
        await project.startAgent(onBacklogTask: 1)
        #expect(backlog.task(1)?.status == .todo)
        #expect(backlog.task(1)?.link == nil)
        #expect(backlog.starting.isEmpty)
        #expect(project.workspaceError != nil)
    }

    @Test("A name whose branch is taken gets -2, -3")
    func takenNameGetsSuffix() async throws {
        let harness = Harness(repository: FakeRepository(branches: ["fix/git-log-keeps", "fix/git-log-keeps-2"]))
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        await project.startAgent(onBacklogTask: 1)
        #expect(created(harness).map(\.branch) == ["fix/git-log-keeps-3"])
        #expect(backlog.task(1)?.status == .inProgress)
    }

    @Test("Start through \"Set up workspaces?\": the task goes in progress once the answer makes the workspace")
    func startAfterSetupQuestion() async throws {
        let harness = Harness(
            workspaceFiles: FakeWorkspaceFiles(entries: []),
            asksFirstWorkspaceSetup: true
        )
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        await project.startAgent(onBacklogTask: 1)
        guard case .setUpWorkspaces = project.dialog else {
            Issue.record("expected the setup question, got \(String(describing: project.dialog))")
            return
        }
        #expect(backlog.task(1)?.status == .todo)
        #expect(backlog.starting.isEmpty)
        await project.answerWorkspaceSetup(.nothing)
        let workspace = try #require(project.workspaces.first)
        #expect(backlog.task(1)?.link == project.backlogLink(of: workspace))
        #expect(backlog.task(1)?.status == .inProgress)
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
        let tab = project.addTab(in: project.main.path, kind: .shell, start: nil)
        project.addTab(in: project.main.path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        try backlog.take(1, link: project.backlogLink(of: pane))
        let task = try #require(backlog.task(1))
        #expect(!backlog.isHeld(task))
        #expect(project.backlogPane(of: task) === pane)
        project.goToBacklogSession(of: task)
        #expect(project.activeTabID == tab.id)
        project.close(tab, answer: .stop)
        #expect(project.backlogPane(of: task) == nil)
    }

    @Test("A plain folder offers no Start agent; the backlog still works")
    func plainFolder() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let project = await harness.open()
        let backlog = try await backlog(of: project)
        let task = try #require(backlog.task(1))
        #expect(project.backlogStartRefusal(of: task) == .noRepository)
        await project.startAgent(onBacklogTask: 1)
        #expect(backlog.task(1)?.status == .todo)
    }
}
