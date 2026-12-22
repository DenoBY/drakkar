import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Subagents' copies whose branch their parent's branch takes after the subagent stopped: the refresh
/// that sees the parent's branch move sends them to the removal check, once per move.
extension SubagentCopiesTests {
    /// Refreshes as the folder watch does when git writes the ref of `branch`.
    private func refreshAfterMove(of branch: String, _ fixture: Fixture) async throws {
        let commonDir = try #require(fixture.project.watch.commonDir)
        let ref = commonDir.appending(path: "refs/heads/\(branch)")
        await fixture.project.refreshGit(.paths([ref.path(percentEncoded: false)]))
    }

    /// Makes a subagent's copy under the main checkout with one commit, after `branchCommand` (such as
    /// `branch -m perf/p2c`) when given, stops its subagent and checks it stays `unmerged`; returns its path.
    private func stoppedCopyWithCommit(
        _ fixture: Fixture,
        id: String,
        file: String = "feature.txt",
        branchCommand: [String] = []
    ) async throws -> String {
        send(fixture, .subagentStart, subagent: id)
        let path = try await makeCopy(fixture, name: "agent-\(id)")
        if !branchCommand.isEmpty { try await fixture.disk.git(branchCommand, in: URL(filePath: path)) }
        try fixture.disk.write(file, "done\n", in: URL(filePath: path))
        try await fixture.disk.commitAll("subagent work", in: URL(filePath: path))
        await fixture.project.refreshGit()
        send(fixture, .subagentStop, subagent: id)
        #expect(await settled(fixture))
        let model = try #require(copy(fixture, at: path))
        guard case .unmerged = model.copyState else {
            Issue.record("expected unmerged, got \(String(describing: model.copyState))")
            return path
        }
        return path
    }

    @Test(
        "A stopped copy whose commit its parent's branch takes later by a fast-forward or a merge goes by itself",
        arguments: ["--ff-only", "--no-ff"]
    )
    func mergedLaterGoes(way: String) async throws {
        let fixture = try await fixture()
        let path = try await stoppedCopyWithCommit(fixture, id: "m1")

        try await fixture.disk.git("merge", way, "--quiet", "--no-edit", "drakkar/agent-m1", in: fixture.disk.repo())
        try await refreshAfterMove(of: "main", fixture)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await eventually { copy(fixture, at: path) == nil })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-m1"))
    }

    @Test("A stopped copy whose commit is cherry-picked into its parent's branch is merged and goes with its branch")
    func cherryPickedLaterGoes() async throws {
        let fixture = try await fixture()
        let repo = fixture.disk.repo()
        // Main moves first, so the pick is a new commit and the copy's stays out of main's history.
        try fixture.disk.write("other.txt", "main\n", in: repo)
        try await fixture.disk.commitAll("main work", in: repo)
        let path = try await stoppedCopyWithCommit(fixture, id: "m2")

        try await fixture.disk.git("cherry-pick", "drakkar/agent-m2", in: repo)
        try await refreshAfterMove(of: "main", fixture)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-m2"))
    }

    @Test("A stopped copy whose cherry-picked file its parent's branch changed again is merged and goes")
    func cherryPickedThenChangedGoes() async throws {
        let fixture = try await fixture()
        let repo = fixture.disk.repo()
        try fixture.disk.write("other.txt", "main\n", in: repo)
        try await fixture.disk.commitAll("main work", in: repo)
        let path = try await stoppedCopyWithCommit(fixture, id: "m6")

        try await fixture.disk.git("cherry-pick", "drakkar/agent-m6", in: repo)
        try fixture.disk.write("feature.txt", "done\nand more\n", in: repo)
        try await fixture.disk.commitAll("more on the picked file", in: repo)
        try await refreshAfterMove(of: "main", fixture)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-m6"))
    }

    @Test("A workspace's stopped copy goes once the workspace's branch takes its commit, by the refresh of that ref")
    func mergedIntoWorkspaceGoes() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "login-redirect")
        let tab = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        send(fixture, .subagentStart, subagent: "m3")
        let path = try await makeCopy(fixture, name: "agent-m3", in: workspace.path, tab: tab)
        try disk.write("alpha.txt", "alpha\n", in: URL(filePath: path))
        try await disk.commitAll("Add alpha", in: URL(filePath: path))
        await project.refreshGit()
        send(fixture, .subagentStop, subagent: "m3")
        #expect(await settled(fixture))
        #expect(disk.exists(URL(filePath: path)))

        try await disk.git("merge", "--quiet", "--no-edit", "drakkar/agent-m3", in: workspace.path)
        try await refreshAfterMove(of: "feature/login-redirect", fixture)
        #expect(await eventually { !disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(disk.exists(workspace.path))
    }

    @Test("A copy whose commit its parent took stays while it has uncommitted files")
    func mergedDirtyCopyStays() async throws {
        let fixture = try await fixture()
        let path = try await stoppedCopyWithCommit(fixture, id: "m4")
        try fixture.disk.write("notes.txt", "wip\n", in: URL(filePath: path))

        try await fixture.disk.git("merge", "--quiet", "--no-edit", "drakkar/agent-m4", in: fixture.disk.repo())
        try await refreshAfterMove(of: "main", fixture)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        #expect(try await branchExists(fixture, "drakkar/agent-m4"))
    }

    @Test("A copy whose commit its parent took stays while its subagent works, and goes when it stops")
    func mergedWorkingCopyStays() async throws {
        let fixture = try await fixture()
        send(fixture, .subagentStart, subagent: "m5")
        let path = try await makeCopy(fixture, name: "agent-m5")
        try fixture.disk.write("feature.txt", "done\n", in: URL(filePath: path))
        try await fixture.disk.commitAll("subagent work", in: URL(filePath: path))
        await fixture.project.refreshGit()

        try await fixture.disk.git("merge", "--quiet", "--no-edit", "drakkar/agent-m5", in: fixture.disk.repo())
        try await refreshAfterMove(of: "main", fixture)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))

        send(fixture, .subagentStop, subagent: "m5")
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
    }

    @Test("A parent's move that leaves out the copy's commit keeps it, and refreshes then check it no more")
    func unrelatedMoveKeepsCopy() async throws {
        let runner = CountingRunner(environment: DiskWorkspaces.environment)
        let fixture = try await fixture(runner: runner)
        let repo = fixture.disk.repo()
        let path = try await stoppedCopyWithCommit(fixture, id: "m6")

        try fixture.disk.write("other.txt", "main\n", in: repo)
        try await fixture.disk.commitAll("main work", in: repo)
        try await refreshAfterMove(of: "main", fixture)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        let model = try #require(copy(fixture, at: path))
        #expect(model.commitsAhead == 1)

        await runner.settle()
        runner.reset()
        await fixture.project.refreshGit()
        #expect(await settled(fixture))
        await runner.settle()
        // The main checkout's status and the copy's; its commit counts are kept by both commits.
        #expect(runner.counts["git status", default: 0] == 2)
        #expect(runner.counts["git rev-list --count", default: 0] == 0)
        #expect(fixture.disk.exists(URL(filePath: path)))
    }

    @Test("A workspace whose commit main takes in is left alone: only subagents' copies go by themselves")
    func mergedWorkspaceStays() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "kept")
        try disk.write("kept.txt", "kept\n", in: workspace.path)
        try await disk.commitAll("Add kept", in: workspace.path)
        await project.refreshGit()

        try await disk.git("merge", "--ff-only", "--quiet", "feature/kept", in: disk.repo())
        try await refreshAfterMove(of: "main", fixture)
        #expect(await settled(fixture))
        #expect(disk.exists(workspace.path))
        #expect(project.workspaces.contains { $0 === workspace })
        #expect(try await branchExists(fixture, "feature/kept"))
    }

    // MARK: - A branch the subagent renamed

    /// The name the copy's sidebar row shows.
    private func rowName(_ model: WorkspaceModel) -> String {
        AgentDefinitions.known.registry.copyRowName(
            branch: model.branch,
            madeOn: model.record.branch,
            folder: model.folderName
        )
    }

    @Test("A copy whose subagent renamed its branch goes with that branch once main fast-forwards to it")
    func renamedThenMergedGoes() async throws {
        let fixture = try await fixture()
        let path = try await stoppedCopyWithCommit(fixture, id: "r1", branchCommand: ["branch", "-m", "perf/p2c"])

        try await fixture.disk.git("merge", "--ff-only", "--quiet", "perf/p2c", in: fixture.disk.repo())
        try await refreshAfterMove(of: "main", fixture)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "perf/p2c"))
    }

    @Test("A copy whose renamed branch is cherry-picked into main is merged and goes with that branch")
    func renamedThenCherryPickedGoes() async throws {
        let fixture = try await fixture()
        let repo = fixture.disk.repo()
        try fixture.disk.write("other.txt", "main\n", in: repo)
        try await fixture.disk.commitAll("main work", in: repo)
        let path = try await stoppedCopyWithCommit(fixture, id: "r2", branchCommand: ["branch", "-m", "perf/p2d"])

        try await fixture.disk.git("cherry-pick", "perf/p2d", in: repo)
        try await refreshAfterMove(of: "main", fixture)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "perf/p2d"))
    }

    @Test("A copy whose subagent renamed its branch and did not get merged stays, its row naming the new branch")
    func renamedUnmergedStays() async throws {
        let fixture = try await fixture()
        let path = try await stoppedCopyWithCommit(fixture, id: "r3", branchCommand: ["branch", "-m", "perf/p2e"])
        // Its stop's check took the renamed branch as the copy's own.
        #expect(await eventually { copy(fixture, at: path)?.record.branch == "perf/p2e" })
        #expect(await settled(fixture))
        let model = try #require(copy(fixture, at: path))
        #expect(rowName(model) == "perf/p2e")
        guard case .unmerged = model.copyState else {
            Issue.record("expected unmerged, got \(String(describing: model.copyState))")
            return
        }
        #expect(fixture.disk.exists(URL(filePath: path)))
        #expect(try await branchExists(fixture, "perf/p2e"))
    }

    @Test("A copy on a branch its subagent made with checkout -b stays after main takes its commit")
    func newBranchStays() async throws {
        let fixture = try await fixture()
        let branchCommand = ["checkout", "-q", "-b", "fix/io"]
        let path = try await stoppedCopyWithCommit(fixture, id: "r4", branchCommand: branchCommand)

        try await fixture.disk.git("merge", "--ff-only", "--quiet", "fix/io", in: fixture.disk.repo())
        try await refreshAfterMove(of: "main", fixture)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        let model = try #require(copy(fixture, at: path))
        #expect(model.record.branch == "drakkar/agent-r4")
        #expect(try await branchExists(fixture, "fix/io"))
        #expect(try await branchExists(fixture, "drakkar/agent-r4"))
    }

    @Test("A copy on an existing branch its subagent checked out stays after main takes its commit, that branch kept")
    func existingBranchStays() async throws {
        let fixture = try await fixture()
        let disk = fixture.disk
        try await disk.git("branch", "develop", in: disk.repo())
        let path = try await stoppedCopyWithCommit(fixture, id: "r5", branchCommand: ["checkout", "-q", "develop"])

        try await disk.git("merge", "--ff-only", "--quiet", "develop", in: disk.repo())
        try await refreshAfterMove(of: "main", fixture)
        #expect(await settled(fixture))
        #expect(disk.exists(URL(filePath: path)))
        #expect(copy(fixture, at: path)?.record.branch == "drakkar/agent-r5")
        #expect(try await branchExists(fixture, "develop"))
    }

    @Test("A branch renamed from the marker's name by an earlier copy of that name is never this copy's own")
    func earlierRenameNotAdopted() async throws {
        let fixture = try await fixture()
        let (disk, repo) = (fixture.disk, fixture.disk.repo())
        // An earlier copy renamed its branch; the user removed that copy, kept the branch and merged it.
        let earlier = try await stoppedCopyWithCommit(fixture, id: "r6", branchCommand: ["branch", "-m", "feature/r6"])
        try await disk.git("worktree", "remove", "--force", earlier, in: repo)
        try await disk.git("merge", "--ff-only", "--quiet", "feature/r6", in: repo)
        await fixture.project.refreshGit()
        #expect(await settled(fixture))
        // Reflog times are whole seconds: the new copy is made a second later than that rename.
        try await Task.sleep(for: .milliseconds(1100))

        let path = try await makeCopy(fixture, name: "agent-r6")
        try await disk.git("switch", "--quiet", "feature/r6", in: URL(filePath: path))
        await fixture.project.refreshGit()
        #expect(await settled(fixture))
        let model = try #require(copy(fixture, at: path))
        #expect(model.record.branch == "drakkar/agent-r6")
        #expect(disk.exists(URL(filePath: path)))

        // Even with the marker's branch gone, the rename is older than the copy.
        try await disk.git("branch", "-D", "drakkar/agent-r6", in: repo)
        fixture.project.agentCopies.scheduleSubagentCopyChecks(of: [model])
        #expect(await settled(fixture))
        #expect(disk.exists(URL(filePath: path)))
        #expect(model.record.branch == "drakkar/agent-r6")
        #expect(try await branchExists(fixture, "feature/r6"))
    }

    // MARK: - Kept for a moment

    @Test("A merged copy kept by its shell tab goes once that tab closes")
    func mergedCopyGoesWhenItsTabCloses() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let path = try await stoppedCopyWithCommit(fixture, id: "k1")
        let model = try #require(copy(fixture, at: path))
        let tab = project.tabState.addTab(in: model.path, kind: .shell, start: nil)

        try await fixture.disk.git("merge", "--ff-only", "--quiet", "drakkar/agent-k1", in: fixture.disk.repo())
        try await refreshAfterMove(of: "main", fixture)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))

        project.tabState.close(tab, answer: .stop)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-k1"))
    }

    @Test("A merged copy kept by a process there goes once that process exits")
    func mergedCopyGoesWhenItsProcessExits() async throws {
        let fixture = try await fixture()
        fixture.disk.app.agentRuns.busyProcessCheckInterval = .milliseconds(50)
        let path = try await stoppedCopyWithCommit(fixture, id: "k2")
        // Started after the copy's last busy check: only the removal check finds it.
        let stray = try await startStray(in: path)
        defer { kill(stray, SIGKILL) }

        try await fixture.disk.git("merge", "--ff-only", "--quiet", "drakkar/agent-k2", in: fixture.disk.repo())
        try await refreshAfterMove(of: "main", fixture)
        #expect(await settled(fixture))
        #expect(fixture.disk.exists(URL(filePath: path)))
        let model = try #require(copy(fixture, at: path))
        #expect(fixture.project.agentCopies.copyState(of: model) == .working)

        kill(stray, SIGKILL)
        #expect(await eventually { !fixture.disk.exists(URL(filePath: path)) })
    }
}
