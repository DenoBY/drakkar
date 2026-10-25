import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Subagents' copies whose branch their parent's branch takes after the subagent stopped: the refresh
/// that sees the parent's branch move sends them to the removal check, once per move.
extension SubagentCopiesTests {
    /// Refreshes as the folder watch does when git writes the ref of `branch`.
    private func refreshAfterMove(of branch: String, _ fixture: Fixture) async throws {
        let commonDir = try #require(fixture.project.commonDir)
        let ref = commonDir.appending(path: "refs/heads/\(branch)")
        await fixture.project.refreshGit(.paths([ref.path(percentEncoded: false)]))
    }

    /// Makes a subagent's copy under the main checkout with one commit, stops its subagent and checks it
    /// stays `unmerged`; returns its path.
    private func stoppedCopyWithCommit(_ fixture: Fixture, id: String, file: String = "feature.txt") async throws
        -> String
    {
        send(fixture, .subagentStart, subagent: id)
        let path = try await makeCopy(fixture, name: "agent-\(id)")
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
        #expect(await eventuallyOnDisk { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await eventuallyOnDisk { copy(fixture, at: path) == nil })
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
        #expect(await eventuallyOnDisk { !fixture.disk.exists(URL(filePath: path)) })
        #expect(await settled(fixture))
        #expect(try await !branchExists(fixture, "drakkar/agent-m2"))
    }

    @Test("A workspace's stopped copy goes once the workspace's branch takes its commit, by the refresh of that ref")
    func mergedIntoWorkspaceGoes() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "login-redirect")
        let tab = project.addTab(in: workspace.path, kind: .shell, start: nil)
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
        #expect(await eventuallyOnDisk { !disk.exists(URL(filePath: path)) })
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
        #expect(await eventuallyOnDisk { !fixture.disk.exists(URL(filePath: path)) })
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
}
