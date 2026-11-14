import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Holds a fake creation in its copy and setup until released.
@MainActor
private final class Latch {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// Creations running alongside refreshes, removals, other projects and agents' MCP calls.
@Suite("Workspace creation alongside other work", .hangGuard)
@MainActor
struct CreationConcurrencyTests {
    /// A project folder on disk with a `.drakkar/workspace/workspace.json` whose setup needs approval.
    private func folderWithSetup() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-creation-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"setup": "make up"}"#.utf8).write(to: folder.appending(path: "workspace.json"))
        return root
    }

    // MARK: - State kept by path

    @Test("A deleted child's task and setup question go with it; a new workspace at its path starts clean")
    func deletedChildLeavesNothing() async throws {
        let harness = Harness(root: try folderWithSetup())
        let project = await harness.open()
        let commands = try #require(project.workspaceSettings().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        let results = await project.newChildWorkspaces(
            parent: project.main,
            requests: [ChildWorkspaceRequest(task: "Old task", name: "old", type: "feature")]
        )
        let old = try #require(try results.first?.get()).workspace
        #expect(project.waitsForApproval(old.path))
        #expect(!project.agentTasks.isEmpty)

        // Deleted: git no longer lists it, and the refresh drops its row.
        harness.git.repository.withLock { $0.workspaces.removeAll { $0 == old.folderName } }
        await project.refreshGit()
        #expect(project.workspaces.isEmpty)
        #expect(project.agentTasks.isEmpty)
        #expect(project.setupApprovals.isEmpty)
        #expect(!project.waitsForApproval(old.path))

        // ⌘N takes the free name again, at the same path.
        harness.worktrees.createSetup.withLock { $0 = nil }
        let fresh = try await project.createWorkspace(NewWorkspaceRequest(agent: .claude)).get()
        #expect(fresh.path == old.path)
        let tab = try #require(project.tab(for: fresh))
        #expect(tab.customTitle != "old")
        #expect(project.setupStatus(at: fresh.path) == nil)
    }

    @Test("A task or setup strip left at a path never reaches the workspace made there next")
    func staleStateAtPath() async throws {
        let harness = Harness()
        let project = await harness.open()
        let path = harness.root.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        let key = PathKey.normalized(path)
        let gone = WorkspaceModel(path: path, isMain: false, branch: "feature/old", folderName: "ws-1")
        project.agentTasks[key] = AgentTask(prompt: "Old task", title: "old", workspace: gone)
        project.setSetupStatus(
            .failed(SetupFailure(code: 1, date: Date(), output: "", agent: .claude, agentRuns: false)),
            at: path
        )

        let fresh = try await project.createWorkspace(NewWorkspaceRequest(agent: .claude)).get()
        #expect(fresh.path == path)
        #expect(project.tab(for: fresh)?.customTitle != "old")
        #expect(project.setupStatus(at: path) == nil)

        // A task held for another workspace object at the path is not taken either.
        project.agentTasks[key] = AgentTask(prompt: "Old task", title: "old", workspace: gone)
        project.startAgent(in: path, agent: .claude)
        #expect(project.tabs(for: fresh).allSatisfy { $0.customTitle != "old" })
    }

    // MARK: - Refresh during a creation

    @Test("A refresh while a creation copies drops a deleted workspace and leaves the new one to its creation")
    func refreshDuringCreation() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        #expect(project.workspaces.map(\.folderName) == ["ws-1"])
        let latch = Latch()
        harness.worktrees.duringCreate.withLock { $0 = { await latch.wait() } }
        let creation = Task { await project.createWorkspace(NewWorkspaceRequest(agent: .shell)) }
        #expect(await eventually { harness.git.repository.withLock { $0.workspaces.count } == 2 })

        // ws-1 is deleted while ws-2 is still copying.
        harness.git.repository.withLock { $0.workspaces.removeAll { $0 == "ws-1" } }
        await project.refreshGit()
        #expect(project.workspaces.isEmpty)
        #expect(project.creatingWorkspaces.count == 1)

        latch.release()
        let made = try await creation.value.get()
        #expect(project.workspaces.map(\.folderName) == ["ws-2"])
        #expect(project.workspaces.first === made)
    }

    @Test("A model left over at a path gives way to the workspace just made there")
    func leftoverModelReplaced() async throws {
        let harness = Harness()
        let project = await harness.open()
        let path = harness.root.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        let leftover = project.adoptCreated(Workspace(name: "ws-1", path: path, branch: "feature/old", isMain: false))
        let fresh = try await project.createWorkspace(NewWorkspaceRequest(agent: .shell)).get()
        #expect(fresh !== leftover)
        #expect(fresh.branch == "worktree-ws-1")
        #expect(project.workspaces.count == 1)
    }

    // MARK: - Names across projects

    @Test("A name held by a creation in one project is held for every project")
    func reservationsShared() async throws {
        let harness = Harness()
        let project = await harness.open()
        let other = ProjectStore(
            project: Project(root: URL(filePath: "/projects/other/", directoryHint: .isDirectory)),
            services: harness.store.services,
            app: harness.store
        )
        project.reservedWorkspaceNames.insert("ws-1")
        #expect(other.reservedWorkspaceNames == ["ws-1"])
        #expect(await other.suggestedWorkspaceName() == "ws-2")
        project.reservedWorkspaceNames.remove("ws-1")
        #expect(harness.store.reservedWorkspaceNames.isEmpty)
    }

    @Test("A free name read before a creation alongside made and released it is looked up again")
    func nameReadBeforeAnotherCreation() async throws {
        let harness = Harness()
        let project = await harness.open()
        // The first creation reads "ws-1" as free, then waits.
        harness.worktrees.slowName.holdNext()
        let late = Task { await project.createWorkspace(NewWorkspaceRequest(agent: .shell)) }
        #expect(await eventually { harness.worktrees.slowName.isHolding })
        // Another takes ws-1, makes it and gives the name back before the first goes on.
        let early = try await project.createWorkspace(NewWorkspaceRequest(agent: .shell)).get()
        #expect(early.folderName == "ws-1")

        harness.worktrees.slowName.release()
        let made = try await late.value.get()
        #expect(made.folderName == "ws-2")
        #expect(harness.git.repository.withLock { $0.workspaces } == ["ws-1", "ws-2"])
    }

    // MARK: - create_workspaces

    private func broker(_ harness: Harness, _ project: ProjectStore) -> (AgentWorkspaceBroker, String) {
        let pane = project.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        return (AgentWorkspaceBroker(app: harness.store), pane?.agentID ?? "")
    }

    private func entries(_ result: MCPToolResult) throws -> [JSONValue] {
        let firstLine = result.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        return try #require(try JSONDecoder().decode(JSONValue.self, from: Data(firstLine.utf8)).arrayValue)
    }

    @Test("create_workspaces answers once the worktree is added; the same call again makes no duplicate")
    func answersBeforeSetup() async throws {
        let harness = Harness()
        let project = await harness.open()
        let (broker, agent) = broker(harness, project)
        let latch = Latch()
        harness.worktrees.duringCreate.withLock { $0 = { await latch.wait() } }
        let tasks: [String: JSONValue] = ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]]

        let first = await broker.call(tool: DrakkarMCPTools.createWorkspaces, arguments: tasks, agentID: agent)
        let entry = try #require(try entries(first).first)
        #expect(!first.isError)
        #expect(entry["status"] == "setting_up")
        #expect(entry["workspace"] == "form")
        #expect(entry["name"] == nil)
        #expect(entry["branch"] == "worktree-ws-1")
        #expect(first.text.contains("workspace_status"))
        #expect(project.creatingWorkspaces.count == 1)

        let status = await broker.call(
            tool: DrakkarMCPTools.workspaceStatus,
            arguments: ["workspace": try #require(entry["workspace"])],
            agentID: agent
        )
        #expect(!status.isError)
        #expect(status.text.contains("\"status\":\"setting_up\""))

        // A retry, as after a dropped connection, joins the creation under way.
        let again = await broker.call(tool: DrakkarMCPTools.createWorkspaces, arguments: tasks, agentID: agent)
        #expect(try entries(again).first?["workspace"] == entry["workspace"])
        #expect(harness.worktrees.createdOptions.withLock { $0.count } == 1)

        latch.release()
        #expect(await eventually { project.creatingWorkspaces.isEmpty })
        let child = try #require(project.workspaces.first)
        #expect(project.tab(for: child)?.customTitle == "form")
        let later = await broker.call(tool: DrakkarMCPTools.createWorkspaces, arguments: tasks, agentID: agent)
        #expect(try entries(later).first?["status"] == "created")
        #expect(harness.worktrees.createdOptions.withLock { $0.count } == 1)
        #expect(project.workspaces.count == 1)
    }

    @Test("create_workspaces says a setup waits for approval when the repository's setup is not approved")
    func answersWaitingForApproval() async throws {
        let harness = Harness(root: try folderWithSetup())
        let project = await harness.open()
        let commands = try #require(project.workspaceSettings().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        let (broker, agent) = broker(harness, project)
        let latch = Latch()
        harness.worktrees.duringCreate.withLock { $0 = { await latch.wait() } }
        let tasks: [String: JSONValue] = ["tasks": [["task": "Build the form", "name": "form"]]]
        let result = await broker.call(tool: DrakkarMCPTools.createWorkspaces, arguments: tasks, agentID: agent)
        #expect(try entries(result).first?["status"] == "waiting_for_setup_approval")
        latch.release()
        #expect(await eventually { project.setupApproval != nil })
    }
}
