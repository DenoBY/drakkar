import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The sweep of a host's own trash: what an earlier run of its engine left there goes once its Undo is over, what this
/// run trashed waits for its own purge.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func theTrashSweepPurgesWhatAnEarlierRunLeft(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let location = fixture.root.appending(path: "location", directoryHint: .isDirectory)
        let maker = HostWorkspaceMaker(client: client)
        let layout = try await maker.layout(
            for: fixture.repository,
            root: location,
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let workspace = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: fixture.repository,
            layout: layout,
            preferences: ProjectPreferences(root: fixture.repository),
            events: { _ in }
        ).workspace
        let batch = UUID()
        // When the run that deletes started: before the Delete however long it takes, and a minute earlier still, as
        // the host's machine keeps its own clock.
        let deleting = Date().addingTimeInterval(-60)
        let removed = await maker.remove(
            plan: [.remove(workspace.path, force: .none), .deleteBranch(try #require(workspace.branch), force: false)],
            in: fixture.repository,
            preferences: ProjectPreferences(root: fixture.repository),
            trash: TrashRequest(root: location, batch: batch),
            projects: nil
        )
        #expect(!removed.trashed.isEmpty)
        let purges = Mutex<[TrashPurge]>([])
        let told: @Sendable (TrashPurge) async -> Void = { purge in purges.withLock { $0.append(purge) } }

        // The run that trashed it, still within its Undo: its own purge comes.
        let current = EngineTrash(remover: maker, undo: .zero, launched: deleting, told: told)
        await current.sweep(root: location, projects: [fixture.repository])
        #expect(await maker.trashedWorktrees(root: location, projects: [fixture.repository]).count == 1)
        #expect(purges.withLock { $0.isEmpty })

        // A run started after it: nothing of this run waits to purge it.
        let next = EngineTrash(remover: maker, undo: .zero, launched: Date().addingTimeInterval(2), told: told)
        await next.sweep(root: location, projects: [fixture.repository])
        #expect(await maker.trashedWorktrees(root: location, projects: [fixture.repository]).isEmpty)
        #expect(purges.withLock { $0.map(\.batches) } == [[batch]])
        await client.disconnect()
    }
}
