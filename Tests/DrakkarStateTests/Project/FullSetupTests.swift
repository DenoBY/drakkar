import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Full setup")
@MainActor
struct FullSetupTests {
    @Test("Run full setup is refused while the setup runs and after it failed, was stopped or skipped, with the reason")
    func refusedBySetup() async throws {
        let fixture = try await workspaceWithFullSetup()
        let (harness, project, workspace) = (fixture.harness, fixture.project, fixture.workspace)
        let path = workspace.path
        let failure = SetupFailure(code: 1, date: Date(), output: "", agent: .claude, agentRuns: true)
        let cases: [(WorkspaceSetupStatus, FullSetupBlock)] = [
            (.failed(failure), .setupFailed),
            (.stopped(failure), .setupStopped),
            (.skipped(SkippedSetup(command: "make")), .setupSkipped),
            (.setupReady(SkippedSetup(command: "make")), .setupSkipped),
            (.skipped(SkippedSetup(command: "make", isRunning: true)), .setupRunning),
        ]
        for (status, block) in cases {
            project.setups.setStatus(status, at: path)
            #expect(project.setups.fullSetupBlock(at: path) == block)
            await project.setups.runFullSetup(in: path)
        }
        #expect(
            [FullSetupBlock.setupRunning, .setupFailed, .setupStopped, .setupSkipped].map(\.reason)
                == ["setup running", "setup failed", "setup stopped", "setup skipped"]
        )
        project.setups.setStatus(nil, at: path)
        project.setups.running[PathKey.normalized(path)] = "make"
        #expect(project.setups.fullSetupBlock(at: path) == .setupRunning)
        await project.setups.runFullSetup(in: path)
        project.setups.running = [:]
        #expect(harness.worktrees.fullSetupRuns.withLock { $0 }.isEmpty)
        #expect(project.setups.fullSetupBlock(at: path) == nil)
    }

    @Test("After a restart, without a strip, the setup's last run in the log refuses the full setup")
    func refusedByLoggedSetup() async throws {
        let fixture = try await workspaceWithFullSetup()
        let (project, workspace) = (fixture.project, fixture.workspace)
        let key = PathKey.normalized(workspace.path)
        let results: [(WorkspaceCommandRun.Result, FullSetupBlock?)] = [
            (.failed(status: 2), .setupFailed),
            (.couldNotStart(reason: "no shell"), .setupFailed),
            (.keptChanges(path: ".drakkar/workspace/setup.sh"), .setupFailed),
            (.cancelled, .setupStopped),
            (.notApproved, .setupSkipped),
            (.succeeded, nil),
        ]
        for (result, block) in results {
            let run = WorkspaceCommandRun(command: "make", started: Date(), duration: 1, result: result, output: "")
            project.services.workspaceRuns.record(run, as: .setup, in: key)
            #expect(project.setups.status(at: workspace.path) == nil)
            #expect(project.setups.fullSetupBlock(at: workspace.path) == block, "\(result)")
        }
    }

    @Test("An agent started despite a failed setup is told the project is not set up, before the full setup's lines")
    func failedSetupInInstructions() async throws {
        let fixture = try await workspaceWithFullSetup(hostKeeps: true)
        let (project, workspace) = (fixture.project, fixture.workspace)
        let key = PathKey.normalized(workspace.path)
        let agent = try #require(project.tabState.tab(for: workspace)?.agentPane).agentID
        let main = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let instructions = { (agent: String) in await fixture.harness.store.toolList(forAgent: agent).instructions }
        let line = "Setup of \(project.project.name) failed — it can't be run in this workspace."
        let results: [(WorkspaceCommandRun.Result, [String])] = [
            (.failed(status: 2), [line]),
            (.couldNotStart(reason: "no shell"), [line]),
            (.keptChanges(path: ".drakkar/workspace/setup.sh"), [line]),
            (.cancelled, [line]),
            (.notApproved, []),
            (.succeeded, []),
        ]
        for (result, lines) in results {
            let run = WorkspaceCommandRun(command: "make", started: Date(), duration: 1, result: result, output: "")
            project.services.workspaceRuns.record(run, as: .setup, in: key)
            let told = try #require(await instructions(agent))
            #expect(told.contains(line) == !lines.isEmpty, "\(result): \(told)")
        }
        #expect(try #require(await instructions(main.agentID)).contains(line) == false)

        let failed = WorkspaceCommandRun(
            command: "make",
            started: Date(),
            duration: 1,
            result: .failed(status: 2),
            output: ""
        )
        project.services.workspaceRuns.record(failed, as: .setup, in: key)
        let told = try #require(await instructions(agent))
        let failedAt = try #require(told.range(of: line))
        let fullAt = try #require(told.range(of: "This workspace is set up light"), "\(told)")
        #expect(failedAt.lowerBound < fullAt.lowerBound)
    }

    @Test("A failed full setup leaves claude running with no shell tab; Run again runs it, as does a later Run")
    func failedThenAgain() async throws {
        let fixture = try await workspaceWithFullSetup()
        let (harness, project, workspace) = (fixture.harness, fixture.project, fixture.workspace)
        let path = workspace.path
        let tab = try #require(project.tabState.tab(for: workspace))
        harness.worktrees.fullSetupResult.withLock {
            $0 = .finished(ProcessResult(status: 3, stderr: Data("no dump\n".utf8)))
        }
        await project.setups.runFullSetup(in: path)
        guard case .fullSetupFailed(let failure) = project.setups.status(at: path) else {
            Issue.record("expected Full setup failed, got \(String(describing: project.setups.status(at: path)))")
            return
        }
        #expect(failure.code == 3 && failure.output == "no dump" && failure.agentRuns && !failure.isRunning)
        #expect(project.tabs(for: workspace).count == 1 && tab.orderedPanes.map(\.kind) == [.claude])
        #expect(project.setups.setupStrip(in: tab)?.pane === tab.agentPane)
        #expect(project.note(for: workspace) == "full setup failed")
        #expect(project.creations.agentStage(of: workspace) == .agentStarted)
        let logged = project.services.workspaceRuns.lastRuns(in: PathKey.normalized(path))
        #expect(logged?.fullSetup?.result == .failed(status: 3) && logged?.setup == nil)
        #expect(project.setups.fullSetupBlock(at: path) == nil)

        harness.worktrees.fullSetupResult.withLock { $0 = .finished(ProcessResult(status: 0)) }
        await project.setups.runFailedSetupAgain(in: path)
        #expect(project.setups.status(at: path) == nil)
        await project.setups.runFullSetup(in: path)
        #expect(harness.worktrees.fullSetupRuns.withLock { $0.count } == 3)
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
        #expect(tab.orderedPanes.map(\.kind) == [.claude])
    }

    @Test("Run full setup with commands not allowed asks Run this setup?; Run runs the full setup, Skip nothing")
    func asksFirst() async throws {
        let fixture = try await workspaceWithFullSetup()
        let (harness, project, workspace) = (fixture.harness, fixture.project, fixture.workspace)
        let path = workspace.path
        askFirst(project)
        await project.setups.runFullSetup(in: path)
        var question = try #require(project.setups.approval)
        #expect(question.runs == .fullSetup && !question.startsAgent)
        #expect(question.commands.fullSetup == "make full")
        // The agent runs on: the row is not "creating…" and the agent that made it is not held.
        #expect(!project.setups.waitsForApproval(path) && !project.isPreparing(workspace))

        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)
        #expect(project.setups.approvals.isEmpty)
        #expect(project.setups.status(at: path) == nil)
        #expect(harness.store.preferences.preferences(for: project.project.root).skippedCommands.isEmpty)
        #expect(harness.worktrees.fullSetupRuns.withLock { $0 }.isEmpty)

        harness.worktrees.fullSetupResult.withLock { $0 = .finished(ProcessResult(status: 0)) }
        await project.setups.runFullSetup(in: path)
        question = try #require(project.setups.approval)
        await project.setups.approveSetup(hash: question.hash)
        #expect(harness.worktrees.fullSetupRuns.withLock { $0 } == [path])
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
        let approved = harness.store.preferences.preferences(for: project.project.root).approvedCommands
        #expect(approved.contains(question.commands))
    }

    @Test("Run on Run this setup? starts no full setup in a workspace whose removal began while it asked")
    func approvedWhileRemoved() async throws {
        let fixture = try await workspaceWithFullSetup()
        let (harness, project, workspace) = (fixture.harness, fixture.project, fixture.workspace)
        let path = workspace.path
        askFirst(project)
        await project.setups.runFullSetup(in: path)
        let question = try #require(project.setups.approval)
        // A full setup waiting for the answer does not hold a Delete back.
        #expect(!project.setups.runsCommand(at: path))
        project.removals.removingWorktrees.insert(PathKey.normalized(path))
        await project.setups.approveSetup(hash: question.hash)
        #expect(harness.worktrees.fullSetupRuns.withLock { $0 }.isEmpty)
        #expect(!project.setups.runsFullSetup(at: path) && project.setups.tasks.isEmpty)
        #expect(project.setups.approvals.isEmpty)
    }

    @Test("Run on Run this setup? shows the full setup running at once; Run full setup and full: true start no second")
    func approvedRunsOnce() async throws {
        let fixture = try await workspaceWithFullSetup()
        let (harness, project, workspace) = (fixture.harness, fixture.project, fixture.workspace)
        let path = workspace.path
        harness.worktrees.fullSetupRunsUntilStopped.withLock { $0 = "" }
        askFirst(project)
        await project.setups.runFullSetup(in: path)
        let question = try #require(project.setups.approval)
        let run = Task { await project.setups.approveSetup(hash: question.hash) }
        // Checked as soon as Run is taken, before its task had a turn to start the full setup.
        for _ in 0..<1000 where !project.setups.approvals.isEmpty { await Task.yield() }
        #expect(project.setups.approvals.isEmpty)
        #expect(project.setups.runsFullSetup(at: path) && project.setups.fullSetupBlock(at: path) == .running)
        // A second full setup, were one to start, ends at once rather than holding the test; the first one holds
        // once it is in the worktree manager, which a task that had no turn yet is not.
        #expect(await eventually { harness.worktrees.fullSetupRuns.withLock { $0 }.count == 1 })
        harness.worktrees.fullSetupRunsUntilStopped.withLock { $0 = nil }
        await project.setups.runFullSetup(in: path)
        #expect(await project.setups.startFullSetup(in: path).value == nil)

        await project.setups.stopSetup(at: path)
        await run.value
        #expect(harness.worktrees.fullSetupRuns.withLock { $0 } == [path])
        #expect(!project.setups.runsFullSetup(at: path))
    }

    @Test("A full setup that needs approval when it runs asks again and is not taken for a skipped setup")
    func needsApprovalMeanwhile() async throws {
        let fixture = try await workspaceWithFullSetup()
        let (harness, project, workspace) = (fixture.harness, fixture.project, fixture.workspace)
        let commands = WorkspaceCommands(setup: nil, teardown: nil, fullSetup: "make full")
        harness.worktrees.fullSetupResult.withLock {
            $0 = .needsApproval(command: "make full", commands: commands, origin: .repository)
        }
        await project.setups.runFullSetup(in: workspace.path)
        #expect(project.setups.status(at: workspace.path) == nil)
        #expect(project.setups.approval?.runs == .fullSetup && project.setups.approval?.commands == commands)
        let logged = project.services.workspaceRuns.lastRuns(in: PathKey.normalized(workspace.path))
        #expect(logged?.fullSetup?.result == .notApproved)
    }

    @Test("Stop full setup stops it with Full setup stopped; the row reads full setup… after needs you, no grey ring")
    func stop() async throws {
        let fixture = try await workspaceWithFullSetup()
        let (harness, project, workspace) = (fixture.harness, fixture.project, fixture.workspace)
        let path = workspace.path
        let tab = try #require(project.tabState.tab(for: workspace))
        harness.worktrees.fullSetupRunsUntilStopped.withLock { $0 = "copying\n" }
        let run = Task { await project.setups.runFullSetup(in: path) }
        #expect(await eventually { project.setups.tasks[PathKey.normalized(path)] != nil })
        #expect(project.setups.runsFullSetup(at: path) && project.setups.runsCommand(at: path))
        #expect(project.setups.runningSetup(at: path) == nil && !project.isPreparing(workspace))
        #expect(project.setups.fullSetupBlock(at: path) == .running)
        #expect(project.note(for: workspace) == "full setup…")
        let pane = try #require(tab.agentPane)
        pane.isStarting = false
        pane.status = .needsYou
        #expect(project.note(for: workspace) == "needs you")
        pane.status = .idle

        await project.setups.stopSetup(at: path)
        await run.value
        guard case .fullSetupStopped(let stop) = project.setups.status(at: path) else {
            Issue.record("expected Full setup stopped, got \(String(describing: project.setups.status(at: path)))")
            return
        }
        #expect(stop.output == "copying" && stop.agentRuns)
        #expect(!project.setups.runsFullSetup(at: path) && !project.setups.runsCommand(at: path))
        #expect(project.note(for: workspace) == "full setup stopped")
        #expect(tab.orderedPanes.map(\.kind) == [.claude])
        let logged = project.services.workspaceRuns.lastRuns(in: PathKey.normalized(path))
        #expect(logged?.fullSetup?.result == .cancelled)
    }

    @Test("A workspace that leaves the list forgets its running full setup")
    func forgotten() async throws {
        let fixture = try await workspaceWithFullSetup()
        let (project, workspace) = (fixture.project, fixture.workspace)
        project.setups.runningFull[PathKey.normalized(workspace.path)] = "make full"
        project.worktrees.forgetWorkspaceState(at: workspace.path)
        #expect(!project.setups.runsFullSetup(at: workspace.path))
    }

    // MARK: - Helpers

    private struct Fixture {
        let harness: Harness
        let project: ProjectStore
        let workspace: WorkspaceModel
    }

    /// Makes the project's full setup `make full` from claude, waiting for "Run this setup?".
    private func askFirst(_ project: ProjectStore) {
        project.updatePreferences { entry in
            entry.fullSetupCommand = nil
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: nil,
                teardown: nil,
                fullSetup: "make full",
                waiting: [.fullSetup]
            )
        }
    }

    /// A project whose own full setup is `make full`, with one workspace whose claude runs.
    ///
    /// - Parameter hostKeeps: Keeps the preferences and the last runs on this Mac's host, which words the agents'
    ///   instructions from them, as the app does.
    /// - Returns: The harness, the project and its workspace.
    /// - Throws: When the project has no workspace.
    private func workspaceWithFullSetup(hostKeeps: Bool = false) async throws -> Fixture {
        let harness = Harness(hostPreferences: hostKeeps, hostRunLog: hostKeeps)
        let project = await harness.open()
        project.updatePreferences { $0.fullSetupCommand = "make full" }
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        #expect(project.tabState.tab(for: workspace)?.orderedPanes.map(\.kind) == [.claude])
        return Fixture(harness: harness, project: project, workspace: workspace)
    }
}
