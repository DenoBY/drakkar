import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

/// `workspace.remove` and `workspace.trash.*`: what every host does the same when a client deletes a workspace on it,
/// takes it back with Undo and purges it.
extension HostSuites.HostConformanceTests {
    /// A project with one commit on the host's machine, its workspaces' root beside it, and the workspace `ws-1`
    /// made there.
    private struct RemovalProject {
        let fixture: GitFixture
        let location: URL
        let workspace: Workspace

        var repository: URL { fixture.repository }
    }

    /// Makes a ``RemovalProject`` on `host` with the git and workspaces of `client`.
    private func removalProject(on host: any HostUnderTest, client: HostClient) async throws -> RemovalProject {
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let location = fixture.root.appending(path: "location", directoryHint: .isDirectory)
        let maker = HostWorkspaceMaker(client: client)
        let layout = try await maker.layout(
            for: fixture.repository,
            root: location,
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let made = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: fixture.repository,
            layout: layout,
            preferences: ProjectPreferences(root: fixture.repository),
            events: { _ in }
        )
        return RemovalProject(fixture: fixture, location: location, workspace: made.workspace)
    }

    @Test(arguments: HostKind.allCases)
    func aWorkspaceGoesToTheTrashComesBackAndIsPurgedOnTheHost(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let maker = HostWorkspaceMaker(client: client)
        let project = try await removalProject(on: host, client: client)
        let (repository, location, workspace) = (project.repository, project.location, project.workspace)
        let disk = project.fixture.disk
        var preferences = ProjectPreferences(root: repository)
        preferences.teardownCommand = "echo \"bye $DRAKKAR_WORKSPACE\""
        let branch = try #require(workspace.branch)
        let steps: [RemovalStep] = [
            .teardown(workspace.path), .remove(workspace.path, force: .none), .deleteBranch(branch, force: false),
        ]
        let batch = UUID()

        let removed = await maker.remove(
            plan: steps,
            in: repository,
            preferences: preferences,
            trash: TrashRequest(root: location, batch: batch),
            projects: nil
        )
        #expect(removed.completed)
        #expect(removed.steps.first?.outcome == .teardownAtPurge)
        let trashed = try #require(removed.trashed.first)
        #expect(trashed.teardown?.workspace == "ws-1")
        #expect(try await !disk.exists(workspace.path))
        #expect(await maker.trashedWorktrees(root: location, projects: [repository]).map(\.entry) == [trashed.entry])

        #expect(await maker.restore(removed.trashed).isEmpty)
        let readme = try await disk.read(workspace.path.appending(path: "README.md"))
        #expect(String(validating: readme, as: UTF8.self) == "hello\n")
        #expect(await maker.trashedWorktrees(root: location, projects: [repository]).isEmpty)

        let again = await maker.remove(
            plan: steps,
            in: repository,
            preferences: preferences,
            trash: TrashRequest(root: location, batch: UUID()),
            projects: nil
        )
        let purged = await maker.purge(again.trashed, teardown: .run(limit: .seconds(120)))
        #expect(purged.failures.isEmpty)
        #expect(purged.teardowns.map(\.run.output) == ["bye ws-1"])
        #expect(purged.erased.map(\.entry) == again.trashed.map(\.entry))
        #expect(try await project.fixture.git("branch", "--list", branch).isEmpty)
        #expect(await maker.trashedWorktrees(root: location, projects: [repository]).isEmpty)
    }

    @Test(arguments: HostKind.allCases)
    func aStoppedPurgeStopsOnlyItsTeardownOnTheHost(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let maker = HostWorkspaceMaker(client: client)
        let project = try await removalProject(on: host, client: client)
        let (repository, location, workspace) = (project.repository, project.location, project.workspace)
        let disk = project.fixture.disk
        let marker = project.fixture.root.appending(path: "teardown/started", directoryHint: .notDirectory)
        try await disk.makeFolders(marker.deletingLastPathComponent())
        var preferences = ProjectPreferences(root: repository)
        preferences.teardownCommand = "touch '\(marker.path(percentEncoded: false))'; exec sleep 60"
        let removed = await maker.remove(
            plan: [.teardown(workspace.path), .remove(workspace.path, force: .none)],
            in: repository,
            preferences: preferences,
            trash: TrashRequest(root: location, batch: UUID()),
            projects: nil
        )
        let purging = Task { await maker.purge(removed.trashed, teardown: .run(limit: .seconds(120))) }
        #expect(await eventually { (try? await disk.exists(marker)) == true })
        purging.cancel()
        let purged = await purging.value
        // Stopped, not failed: the entry stays in the trash unmarked, for the next purge.
        #expect(purged.erased.isEmpty)
        let kept = await maker.trashedWorktrees(root: location, projects: [repository])
        #expect(kept.map(\.entry) == removed.trashed.map(\.entry))
        #expect(kept.first?.failedTeardown == nil)
        #expect(kept.first?.teardown != nil)
    }

    @Test(arguments: HostKind.allCases)
    func aRemovalWhoseStreamWasCutTellsItsOutcomeAfterTheClientIsBack(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let maker = HostWorkspaceMaker(client: client)
        let project = try await removalProject(on: host, client: client)
        let (repository, workspace, disk) = (project.repository, project.workspace, project.fixture.disk)
        let folder = project.fixture.root.appending(path: "teardown", directoryHint: .isDirectory)
        let started = folder.appending(path: "started").path(percentEncoded: false)
        let release = folder.appending(path: "release").path(percentEncoded: false)
        try await disk.makeFolders(folder)
        var preferences = ProjectPreferences(root: repository)
        preferences.teardownCommand = "touch '\(started)'; while [ ! -e '\(release)' ]; do sleep 0.1; done; echo bye"

        let removing = Task {
            await maker.remove(
                plan: [.teardown(workspace.path), .remove(workspace.path, force: .none)],
                in: repository,
                preferences: preferences,
                trash: nil,
                projects: nil
            )
        }
        #expect(await eventually { (try? await disk.exists(URL(filePath: started))) == true })
        // The stream is cut while the teardown runs; the host goes on with the removal.
        await client.disconnect()
        try await client.connect(over: try await host.connect())
        try await disk.write("", to: URL(filePath: release))

        let removed = await removing.value
        #expect(removed.completed)
        #expect(removed.steps.map(\.step) == [.teardown(workspace.path), .remove(workspace.path, force: .none)])
        #expect(try await !disk.exists(workspace.path))
    }

    @Test("A removal whose host was not reached removes nothing and says why at its first step")
    func unreachedRemoval() async throws {
        let maker = HostWorkspaceMaker(client: client(of: try HostKind.inProcess.start()))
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
