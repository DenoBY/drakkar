import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

@MainActor
@Suite("What devices hear of the window's setups, and the tasks that wait for them", .hangGuard)
struct SetupNewsTests {
    private static let task = "Fix the cart, then tell me"
    private static let held = WorkspaceSetup(
        .failed,
        reason: "It exited with code 7.",
        agent: .held,
        actions: [.runAgain, .startAgent]
    )

    private func begin(in project: ProjectStore, by device: String? = nil) async throws -> WorkspaceModel {
        let results = await project.creations.newChildWorkspaces(
            parent: project.main,
            requests: [
                ChildWorkspaceRequest(task: Self.task, name: "cart", agent: .claude, model: "haiku", device: device)
            ]
        )
        return try #require(try results.first?.get()).workspace
    }

    private func told(_ project: ProjectStore) -> [WorkspaceSetup] {
        project.toldSetups(ofProject: ProjectID()).map(\.setup)
    }

    private func exits(_ status: Int32) -> SetupOutcome { .finished(ProcessResult(status: status)) }

    private func relaunch(_ harness: Harness) async throws -> (app: AppStore, project: ProjectStore) {
        await harness.store.shutdown()
        let app = AppStore(services: harness.store.services, thisMac: .inProcess(), commandShortcut: { _, _ in nil })
        await app.start(launchDirectory: nil)
        return (app, try #require(app.appWindows.projects.first))
    }

    private func requireTask(_ project: ProjectStore, _ workspace: WorkspaceModel) async throws {
        let pane = try #require(project.tabs(for: workspace).flatMap(\.orderedPanes).first { $0.kind == .claude })
        #expect(await eventually { pane.command?.command?.contains(Self.task) == true })
        #expect(pane.command?.command?.contains("haiku") == true)
        #expect(project.creations.awaitedAgents.isEmpty)
    }

    @Test("Each step is told, and an agent started elsewhere takes its task behind the tab in front")
    func eachStep() async throws {
        let harness = Harness()
        let project = await harness.open()
        let front = project.tabState.newTab(.shell)
        let copied = Latch()
        harness.worktrees.duringCreate.withLock { $0 = { await copied.wait() } }
        harness.worktrees.createSetup.withLock { $0 = exits(7) }
        let creation = Task { try await begin(in: project) }
        #expect(await eventually { told(project) == [WorkspaceSetup(.preparing, agent: .comes)] })
        #expect(project.layout().awaitedAgents?.map(\.prompt) == [Self.task])
        copied.open()
        let workspace = try await creation.value
        #expect(told(project) == [Self.held])

        let folder = workspace.path
        #expect(!project.act(.stop, onSetupAt: folder))
        #expect(project.act(.startAgent, onSetupAt: folder))
        #expect(!project.act(.startAgent, onSetupAt: folder))
        try await requireTask(project, workspace)
        #expect(project.activeTab === front)
        #expect(await eventually { told(project).first?.agent == nil })
        #expect(told(project).first?.state == .failed)
    }

    @Test("A setup whose machine did not answer did not start; its reason stays on the Mac")
    func didNotStart() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.createSetup.withLock { $0 = .couldNotStart(reason: "make SECRET: not there") }
        _ = try await begin(in: project)
        var expected = Self.held
        expected.reason = "It did not start."
        #expect(told(project) == [expected])
    }

    @Test("Run again and Stop asked elsewhere run as the strip's; what a run leads to is told")
    func runAgainAndStop() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.updatePreferences { $0.setupCommand = "make up" }
        let front = project.tabState.newTab(.shell)
        harness.worktrees.createSetup.withLock { $0 = exits(7) }
        let workspace = try await begin(in: project)
        harness.worktrees.setupRunsUntilStopped.withLock { $0 = ("make up", "") }
        #expect(project.act(.runAgain, onSetupAt: workspace.path))
        let running = WorkspaceSetup(.running, agent: .comes, actions: [.stop])
        #expect(await eventually { told(project) == [running] })
        #expect(project.act(.stop, onSetupAt: workspace.path))
        let stopped = WorkspaceSetup(.stopped, agent: .held, actions: [.runAgain, .startAgent])
        #expect(await eventually { told(project) == [stopped] })

        harness.worktrees.setupRunsUntilStopped.withLock { $0 = nil }
        harness.worktrees.setupResult.withLock { $0 = exits(0) }
        #expect(project.act(.runAgain, onSetupAt: workspace.path))
        #expect(await eventually { project.setups.status(at: workspace.path) == nil })
        try await requireTask(project, workspace)
        #expect(project.activeTab === front)
        #expect(await eventually { told(project) == [WorkspaceSetup(.succeeded)] })
    }

    @Test("The engine is told by the workspace's id, and no word of the command reaches it")
    func toldTheEngine() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        let workspace = try #require(project.workspaces.first)
        workspace.record.id = UUID()
        project.setups.running[PathKey.normalized(workspace.path)] = "make SECRET"
        #expect(await eventually { await engine.isolated { $0.setups.shown.count } == 1 })
        let shown = await engine.isolated { $0.setups.shown }
        #expect(shown.keys.first == workspace.record.id)
        #expect(shown.values.first?.setup == WorkspaceSetup(.running, actions: [.stop]))
        project.setups.running = [:]
        #expect(await eventually { await engine.isolated { $0.setups.shown.isEmpty } })
    }

    @Test("After a relaunch the strip of a failed setup still holds the agent, which starts on its task")
    func failedBeforeARelaunch() async throws {
        let harness = Harness()
        harness.worktrees.createSetup.withLock { $0 = exits(7) }
        _ = try await begin(in: await harness.open())
        let (app, project) = try await relaunch(harness)
        defer { withExtendedLifetime(app) {} }
        #expect(await eventually { told(project) == [Self.held] })
        let workspace = try #require(project.workspaces.first)
        #expect(project.tabs(for: workspace).map { $0.orderedPanes.map(\.kind) } == [[.shell]])
        guard case .failed(let failure)? = project.setups.status(at: workspace.path) else {
            Issue.record("No Setup failed")
            return
        }
        #expect(failure.code == 7 && project.setups.shellPane(failure.shellPaneID) != nil)
        project.setups.startAgentDespiteSetup(in: workspace.path)
        try await requireTask(project, workspace)
    }

    private enum Absence: CaseIterable {
        case machineCannotTell, diskAway, removed
    }

    @Test(
        "An agent that waits is forgotten at a launch only when its workspace is known to be gone",
        arguments: Absence.allCases
    )
    private func workspaceNotListedAtALaunch(_ absence: Absence) async throws {
        let harness = Harness()
        harness.worktrees.createSetup.withLock { $0 = exits(7) }
        let folder = try await begin(in: await harness.open()).path
        let listed = harness.git.repository.withLock { $0.workspaces }
        if absence == .diskAway {
            harness.inventory.goneWorkspaces.withLock { $0 = [folder.lastPathComponent] }
        } else {
            harness.git.repository.withLock { $0.workspaces = [] }
        }
        if absence == .machineCannotTell { harness.files.unknown.withLock { $0 = [PathKey.normalized(folder)] } }
        let (app, project) = try await relaunch(harness)
        defer { withExtendedLifetime(app) {} }
        await project.creations.holdingRestored?.value
        #expect(project.workspaces.isEmpty)
        let kept = project.layout().awaitedAgents
        guard absence != .removed else {
            #expect(kept == nil)
            return
        }
        #expect(kept?.map(\.prompt) == [Self.task])

        harness.files.unknown.withLock { $0 = [] }
        harness.inventory.goneWorkspaces.withLock { $0 = [] }
        harness.git.repository.withLock { $0.workspaces = listed }
        await project.refreshGit()
        #expect(await eventually { told(project) == [Self.held] })
        let workspace = try #require(project.workspaces.first)
        project.setups.startAgentDespiteSetup(in: workspace.path)
        try await requireTask(project, workspace)
    }

    @Test("Drakkar closed while the setup ran: Setup stopped holds the agent, and Run again starts it on its task")
    func closedWhileItRan() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.duringCreate.withLock { $0 = { try? await Task.sleep(for: .seconds(600)) } }
        let creation = Task { try? await begin(in: project) }
        #expect(await eventually { !project.creations.awaitedAgents.isEmpty })
        let (app, after) = try await relaunch(harness)
        defer { withExtendedLifetime(app) {} }
        creation.cancel()
        #expect(await eventually { told(after) == [.cutShort(holdsAgent: true)] })
        let workspace = try #require(after.workspaces.first)
        #expect(after.tabs(for: workspace).map { $0.orderedPanes.map(\.kind) } == [[.shell]])
        await after.setups.runFailedSetupAgain(in: workspace.path)
        try await requireTask(after, workspace)
    }

    @Test("A project closed with an agent that waits keeps its task, though no tab of it was open")
    func closedProject() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.createSetup.withLock { $0 = exits(7) }
        let made = try await begin(in: project)
        for tab in project.tabs(for: made) { project.tabState.close(tab, answer: .stop) }
        harness.store.appWindows.closeProject(project)
        let reopened = await harness.store.opened(harness.root)
        #expect(await eventually { told(reopened) == [Self.held] })
        let workspace = try #require(reopened.workspaces.first)
        #expect(reopened.act(.startAgent, onSetupAt: workspace.path))
        try await requireTask(reopened, workspace)
    }

    @Test("“Run this setup?” open when Drakkar was closed is asked again; Skip starts the agent on its task")
    func askedBeforeARelaunch() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-setup-news-\(UUID().uuidString)", directoryHint: .isDirectory)
        let settings = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"setup": "make up"}"#.utf8).write(to: settings.appending(path: "workspace.json"))
        let harness = Harness(root: root)
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        _ = try await begin(in: project)
        let waits = WorkspaceSetup(.waitsForApproval, agent: .comes)
        #expect(told(project) == [waits])

        let (app, after) = try await relaunch(harness)
        defer { withExtendedLifetime(app) {} }
        #expect(await eventually { told(after) == [waits] })
        let workspace = try #require(after.workspaces.first)
        #expect(!after.act(.startAgent, onSetupAt: workspace.path))
        after.setups.skipSetup(hash: try #require(after.setups.approval).hash)
        try await requireTask(after, workspace)
        #expect(await eventually { told(after) == [WorkspaceSetup(.skipped)] })
    }

    private func removeDevices(_ harness: Harness) async throws {
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        #expect(
            await eventually {
                await engine.isolated { $0.publish(.devices(DevicesState()), key: "") }
                return harness.store.devices.isRemoved("one")
            }
        )
    }

    @Test("The agent of a workspace a removed device began waits with its task, which the user starts")
    func begunByARemovedDevice() async throws {
        let harness = Harness()
        let project = await harness.open()
        let copied = Latch()
        harness.worktrees.duringCreate.withLock { $0 = { await copied.wait() } }
        let creation = Task { try await begin(in: project, by: "one") }
        #expect(await eventually { !project.creations.awaitedAgents.isEmpty })
        #expect(project.layout().awaitedAgents?.map(\.device) == ["one"])
        try await removeDevices(harness)
        copied.open()
        let workspace = try await creation.value
        var held = WorkspaceSetup(.stopped, agent: .held, actions: [.runAgain, .startAgent])
        held.reason = WorkspaceCommandRun.deviceRemoved
        #expect(told(project) == [held])
        #expect(project.tabs(for: workspace).map { $0.orderedPanes.map(\.kind) } == [[.shell]])

        #expect(project.act(.runAgain, onSetupAt: workspace.path, by: "one"))
        #expect(await eventually { project.setups.status(at: workspace.path) == nil || told(project) == [held] })
        #expect(await eventually { told(project) == [held] })
        #expect(project.tabs(for: workspace).map { $0.orderedPanes.map(\.kind) } == [[.shell]])

        project.setups.startAgentDespiteSetup(in: workspace.path)
        try await requireTask(project, workspace)
    }

    @Test("Who began a workspace is known after a relaunch")
    func deviceAfterARelaunch() async throws {
        let harness = Harness()
        harness.worktrees.createSetup.withLock { $0 = exits(7) }
        _ = try await begin(in: await harness.open(), by: "one")
        let (app, project) = try await relaunch(harness)
        defer { withExtendedLifetime(app) {} }
        #expect(await eventually { told(project) == [Self.held] })
        #expect(project.creations.agentTasks.values.map(\.device) == ["one"])
    }

    @Test("Skip of “Run this setup?” starts no agent of a removed device")
    func skippedAfterTheDeviceWent() async throws {
        let harness = Harness()
        let project = await harness.open()
        let commands = WorkspaceCommands(setup: "make up", teardown: nil)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        let workspace = try await begin(in: project, by: "one")
        try await removeDevices(harness)
        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)
        #expect(told(project).first?.agent == .held)
        #expect(project.act(.startAgent, onSetupAt: workspace.path))
        try await requireTask(project, workspace)
    }
}
