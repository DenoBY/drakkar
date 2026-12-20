import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Stop setup")
@MainActor
struct SetupStopTests {
    @Test("Stop setup on a creating row makes the workspace with Setup stopped, the output so far and no claude")
    func stopWhileCreating() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.setupRunsUntilStopped.withLock { $0 = ("npm run dev\nnpm test", "ready on :3000\n") }
        let creation = Task { await project.creations.newWorkspace(agent: .claude) }
        #expect(await eventually { project.creations.pending.first?.setupCommand == "npm run dev" })
        project.creations.stopSetup(of: try #require(project.creations.pending.first?.id))
        await creation.value

        let workspace = try #require(project.workspaces.first)
        guard case .stopped(let stop) = project.setups.status(at: workspace.path) else {
            Issue.record(
                "expected a stopped setup, got \(String(describing: project.setups.status(at: workspace.path)))"
            )
            return
        }
        #expect(stop.code == nil && !stop.agentRuns && !stop.isRunning)
        #expect(stop.output == "ready on :3000")
        let tab = try #require(project.tabState.tab(for: workspace))
        #expect(tab.orderedPanes.map(\.kind) == [.shell])
        #expect(project.setups.setupStrip(in: tab)?.pane.id == stop.shellPaneID)

        project.setups.startAgentDespiteSetup(in: workspace.path)
        #expect(project.setups.status(at: workspace.path) == nil)
        #expect(tab.orderedPanes.map(\.kind) == [.claude])
    }

    @Test("While files are copied a creating row has no setup to stop")
    func nothingToStopWhileCopying() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.duringCreate.withLock { hook in
            hook = {
                let pending = project.creations.pending.first
                #expect(pending != nil && pending?.setupCommand == nil)
                if let pending { project.creations.stopSetup(of: pending.id) }
            }
        }
        harness.worktrees.createSetup.withLock { $0 = .finished(ProcessResult(status: 0)) }
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        #expect(project.setups.status(at: workspace.path) == nil)
        #expect(project.tabState.tab(for: workspace)?.orderedPanes.map(\.kind) == [.claude])
    }

    @Test("Stop during Run again keeps claude waiting; Run again from Setup stopped runs as from Setup failed")
    func stopRunAgain() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.updatePreferences { $0.setupCommand = "npm run dev" }
        harness.worktrees.createSetup.withLock { $0 = .finished(ProcessResult(status: 1)) }
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let tab = try #require(project.tabState.tab(for: workspace))

        harness.worktrees.setupRunsUntilStopped.withLock { $0 = ("npm run dev", "") }
        let again = Task { await project.setups.runFailedSetupAgain(in: workspace.path) }
        #expect(await eventually { project.setups.runningSetup(at: workspace.path) == "npm run dev" })
        await project.setups.stopSetup(at: workspace.path)
        await again.value
        guard case .stopped(let stop) = project.setups.status(at: workspace.path) else {
            Issue.record(
                "expected a stopped setup, got \(String(describing: project.setups.status(at: workspace.path)))"
            )
            return
        }
        #expect(!stop.isRunning && !stop.agentRuns && stop.output.isEmpty)
        #expect(project.setups.runningSetup(at: workspace.path) == nil)
        #expect(!project.setups.runsCommand(at: workspace.path))
        #expect(tab.orderedPanes.map(\.kind) == [.shell])

        harness.worktrees.setupRunsUntilStopped.withLock { $0 = nil }
        harness.worktrees.setupResult.withLock { $0 = .finished(ProcessResult(status: 0)) }
        await project.setups.runFailedSetupAgain(in: workspace.path)
        #expect(project.setups.status(at: workspace.path) == nil)
        #expect(tab.orderedPanes.map(\.kind) == [.claude])
    }

    @Test("Running again from Setup stopped, the strip stays Setup stopped and shows it running")
    func runningAgainFromStopped() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.setupRunsUntilStopped.withLock { $0 = ("make up", "") }
        let creation = Task { await project.creations.newWorkspace(agent: .claude) }
        #expect(await eventually { project.creations.pending.first?.setupCommand != nil })
        project.creations.stopSetup(of: try #require(project.creations.pending.first?.id))
        await creation.value
        let workspace = try #require(project.workspaces.first)

        let again = Task { await project.setups.runFailedSetupAgain(in: workspace.path) }
        #expect(await eventually { project.setups.runningSetup(at: workspace.path) != nil })
        guard case .stopped(let running) = project.setups.status(at: workspace.path) else {
            Issue.record("expected Setup stopped while it runs again")
            return
        }
        #expect(running.isRunning)
        #expect(project.setups.runsCommand(at: workspace.path))
        await project.setups.stopSetup(at: workspace.path)
        await again.value
    }

    @Test("A setup stopped under a running claude leaves it running: claude runs without it")
    func stopUnderRunningAgent() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.updatePreferences { $0.setupCommand = "docker compose up" }
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let tab = try #require(project.tabState.tab(for: workspace))

        harness.worktrees.setupRunsUntilStopped.withLock { $0 = ("docker compose up", "") }
        let run = project.setups.startSetupAgain(in: workspace.path)
        #expect(await eventually { project.setups.tasks[PathKey.normalized(workspace.path)] != nil })
        await project.setups.stopSetup(at: workspace.path)
        #expect(await run.value?.result == .cancelled)
        guard case .stopped(let stop) = project.setups.status(at: workspace.path) else {
            Issue.record("expected a stopped setup")
            return
        }
        #expect(stop.agentRuns)
        #expect(tab.orderedPanes.map(\.kind) == [.claude])
        #expect(project.tabs(for: workspace).count == 1)
    }

    @Test(
        "Ask claude to fix is for a failed setup only: it hands over the workspace, the code, the output and settings"
    )
    func fixOnlyFailed() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.updatePreferences { $0.setupCommand = "npm run dev" }
        harness.worktrees.setupRunsUntilStopped.withLock { $0 = ("npm run dev", "ready on :3000\n") }
        let creation = Task { await project.creations.newWorkspace(agent: .claude) }
        #expect(await eventually { project.creations.pending.first?.setupCommand != nil })
        project.creations.stopSetup(of: try #require(project.creations.pending.first?.id))
        await creation.value
        let workspace = try #require(project.workspaces.first)
        #expect(project.setups.setupFix(at: workspace.path) == nil)

        harness.worktrees.setupRunsUntilStopped.withLock { $0 = nil }
        harness.worktrees.setupResult.withLock {
            $0 = .finished(ProcessResult(status: 127, stdout: Data(), stderr: Data("npm: not found\n".utf8)))
        }
        await project.setups.runFailedSetupAgain(in: workspace.path)
        let fix = try #require(project.setups.setupFix(at: workspace.path))
        #expect(fix.workspace == project.toolName(of: workspace))
        #expect(!fix.folderOfSeveral)
        #expect(fix.projects.map(\.name) == [project.project.name])
        #expect(fix.projects.first?.code == 127)
        #expect(fix.projects.first?.output == "npm: not found")
        #expect(fix.projects.first?.settings?.setup == "npm run dev")
        // The agent still waits in the shell: the fix runs in a tab of its own.
        #expect(project.tabState.tab(for: workspace)?.orderedPanes.map(\.kind) == [.shell])
    }

    @Test("Stop setup with none running does nothing")
    func nothingRunning() async throws {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        await project.setups.stopSetup(at: workspace.path)
        #expect(project.setups.status(at: workspace.path) == nil)
    }
}
