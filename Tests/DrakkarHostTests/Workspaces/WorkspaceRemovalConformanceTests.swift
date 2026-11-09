import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

/// `workspace.remove` and `workspace.trash.*`: what every host does the same when a client deletes a workspace on it,
/// takes it back with Undo and purges it.
extension HostConformanceTests {
    /// A project with one commit, its workspaces' root beside it, and the workspace `ws-1` made there.
    private struct RemovalProject {
        let repo: TempRepository
        let location: URL
        let workspace: Workspace
    }

    /// Makes a ``RemovalProject`` with `maker`.
    private func removalProject(_ maker: HostWorkspaceMaker) async throws -> RemovalProject {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        let location = repo.sibling("location")
        let layout = try await maker.layout(for: repo.url, root: location, legacyFolder: ".worktrees", isRepository: true)
        let made = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: repo.url,
            layout: layout,
            preferences: ProjectPreferences(root: repo.url),
            events: { _ in }
        )
        return RemovalProject(repo: repo, location: location, workspace: made.workspace)
    }

    @Test(arguments: HostKind.allCases)
    func aWorkspaceGoesToTheTrashComesBackAndIsPurgedOnTheHost(kind: HostKind) async throws {
        try #require(TempRepository.gitAvailable)
        let host = kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let maker = HostWorkspaceMaker(client: client)
        let project = try await removalProject(maker)
        let (repo, location, workspace) = (project.repo, project.location, project.workspace)
        var preferences = ProjectPreferences(root: repo.url)
        preferences.teardownCommand = "echo \"bye $DRAKKAR_WORKSPACE\""
        let branch = try #require(workspace.branch)
        let steps: [RemovalStep] = [
            .teardown(workspace.path), .remove(workspace.path, force: .none), .deleteBranch(branch, force: false),
        ]
        let batch = UUID()

        let removed = await maker.remove(
            plan: steps,
            in: repo.url,
            preferences: preferences,
            trash: TrashRequest(root: location, batch: batch),
            projects: nil
        )
        #expect(removed.completed)
        #expect(removed.steps.first?.outcome == .teardownAtPurge)
        let trashed = try #require(removed.trashed.first)
        #expect(trashed.teardown?.workspace == "ws-1")
        #expect(!FileManager.default.fileExists(atPath: workspace.path.path(percentEncoded: false)))
        #expect(await maker.trashedWorktrees(root: location, projects: [repo.url]).map(\.entry) == [trashed.entry])

        #expect(await maker.restore(removed.trashed).isEmpty)
        #expect(repo.read("README.md", in: workspace.path) == "readme\n")
        #expect(await maker.trashedWorktrees(root: location, projects: [repo.url]).isEmpty)

        let again = await maker.remove(
            plan: steps,
            in: repo.url,
            preferences: preferences,
            trash: TrashRequest(root: location, batch: UUID()),
            projects: nil
        )
        let purged = await maker.purge(again.trashed, teardown: .run(limit: .seconds(30)))
        #expect(purged.failures.isEmpty)
        #expect(purged.teardowns.map(\.run.output) == ["bye ws-1"])
        #expect(purged.erased.map(\.entry) == again.trashed.map(\.entry))
        #expect(try await repo.git("branch", "--list", branch).isEmpty)
        #expect(await maker.trashedWorktrees(root: location, projects: [repo.url]).isEmpty)
    }

    @Test(arguments: HostKind.allCases)
    func aStoppedPurgeStopsOnlyItsTeardownOnTheHost(kind: HostKind) async throws {
        try #require(TempRepository.gitAvailable)
        let host = kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let maker = HostWorkspaceMaker(client: client)
        let project = try await removalProject(maker)
        let (repo, location, workspace) = (project.repo, project.location, project.workspace)
        let marker = repo.sibling("teardown").appending(path: "started", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        var preferences = ProjectPreferences(root: repo.url)
        preferences.teardownCommand = "touch '\(marker.path(percentEncoded: false))'; exec sleep 60"
        let removed = await maker.remove(
            plan: [.teardown(workspace.path), .remove(workspace.path, force: .none)],
            in: repo.url,
            preferences: preferences,
            trash: TrashRequest(root: location, batch: UUID()),
            projects: nil
        )
        let purging = Task { await maker.purge(removed.trashed, teardown: .run(limit: .seconds(120))) }
        #expect(await eventually { FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) })
        purging.cancel()
        let purged = await purging.value
        // Stopped, not failed: the entry stays in the trash unmarked, for the next purge.
        #expect(purged.erased.isEmpty)
        let kept = await maker.trashedWorktrees(root: location, projects: [repo.url])
        #expect(kept.map(\.entry) == removed.trashed.map(\.entry))
        #expect(kept.first?.failedTeardown == nil)
        #expect(kept.first?.teardown != nil)
    }

    @Test("A removal whose host was not reached removes nothing and says why at its first step")
    func unreachedRemoval() async {
        let maker = HostWorkspaceMaker(client: client(of: HostKind.inProcess.start()))
        let folder = URL(filePath: "/tmp/repo-ws-1", directoryHint: .isDirectory)
        let steps: [RemovalStep] = [.remove(folder, force: .none), .deleteBranch("ws-1", force: false)]
        let removed = await maker.remove(
            plan: steps,
            in: URL(filePath: "/tmp/repo", directoryHint: .isDirectory),
            preferences: ProjectPreferences(root: URL(filePath: "/tmp/repo", directoryHint: .isDirectory)),
            trash: nil,
            projects: nil
        )
        #expect(removed.steps.map(\.step) == [steps[0]])
        #expect(removed.steps.first?.failed == true)
        #expect(removed.skipped == [steps[1]])
        #expect(removed.trashed.isEmpty)
    }
}
