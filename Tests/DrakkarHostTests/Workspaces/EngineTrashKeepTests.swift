import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// The host as the one keeper of its machine's trash: what a client's Delete trashed is kept there while its Undo is
/// offered and purged by the host after; a client's Undo and purge go through the keeper, which then purges nothing of
/// theirs.
extension HostSuites.HostConformanceTests {
    /// A project laid out under `location` with no workspace yet, reached through `client`.
    private func trashProject(on host: any HostUnderTest, with client: HostClient) async throws
        -> (fixture: GitFixture, layout: WorktreeLayout)
    {
        try await client.connect(over: try await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let layout = try await HostWorkspaceMaker(client: client).layout(
            for: fixture.repository,
            root: fixture.root.appending(path: "location", directoryHint: .isDirectory),
            legacyFolder: ".worktrees",
            isRepository: true
        )
        return (fixture, layout)
    }

    /// Makes a workspace of the project and removes it into the trash under `batch`, as a client's Delete does.
    private func trashedWorkspace(
        of fixture: GitFixture,
        layout: WorktreeLayout,
        through client: HostClient,
        batch: UUID
    ) async throws -> (workspace: URL, records: [TrashedWorktree]) {
        let maker = HostWorkspaceMaker(client: client)
        let preferences = ProjectPreferences(root: fixture.repository)
        let workspace = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: fixture.repository,
            layout: layout,
            preferences: preferences,
            events: { _ in }
        ).workspace
        let removed = await maker.remove(
            plan: [.remove(workspace.path, force: .none), .deleteBranch(try #require(workspace.branch), force: false)],
            in: fixture.repository,
            preferences: preferences,
            trash: TrashRequest(root: layout.root, batch: batch),
            projects: nil
        )
        #expect(!removed.trashed.isEmpty)
        return (workspace.path, removed.trashed)
    }

    /// The Deletes of the next purge the host tells of one of `batches` among `deliveries`, the topic's other events
    /// skipped: a shared host purges other tests' Deletes too.
    private static func nextPurge(
        of batches: Set<UUID>,
        _ deliveries: inout AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator
    ) async throws -> [UUID]? {
        while let delivery = try await deliveries.next() {
            guard case .event(let event) = delivery, event.kind == TrashPurge.kind else { continue }
            let purged = try JSONDecoder().decode(TrashPurge.self, from: JSONEncoder().encode(event.payload)).batches
            guard !batches.isDisjoint(with: purged) else { continue }
            return purged
        }
        return nil
    }

    /// Follows the topic `workspaces` through `client` from the moment the host has the subscription on.
    private func followingTrash(through client: HostClient) async throws
        -> AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator
    {
        var deliveries = await client.events([.workspaces]).makeAsyncIterator()
        guard case .snapshot? = try await deliveries.next() else {
            Issue.record("expected the snapshot of the topic first")
            return deliveries
        }
        return deliveries
    }

    @Test(arguments: HostKind.allCases)
    func whatAClientsDeleteTrashedTheHostPurgesOnceItsUndoIsOver(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        let (fixture, layout) = try await trashProject(on: host, with: client)
        var deliveries = try await followingTrash(through: client)
        let batch = UUID()
        let trashed = try await trashedWorkspace(of: fixture, layout: layout, through: client, batch: batch)
        let deletes = HostWorkspaceDeletes(client: client)

        try await deletes.keep(trashed.records, batch: batch, undo: .milliseconds(200))
        #expect(try await Self.nextPurge(of: [batch], &deliveries) == [batch])
        let left = await HostWorkspaceMaker(client: client).trashedWorktrees(
            root: layout.root,
            projects: [fixture.repository]
        )
        #expect(left.isEmpty, "\(left)")
        await client.disconnect()
    }

    @Test(arguments: HostKind.allCases)
    func anUndoOrAPurgeOfTheClientGoesThroughTheHostsKeeper(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        let (fixture, layout) = try await trashProject(on: host, with: client)
        var deliveries = try await followingTrash(through: client)
        let deletes = HostWorkspaceDeletes(client: client)
        let undone = UUID()
        let first = try await trashedWorkspace(of: fixture, layout: layout, through: client, batch: undone)
        let purged = UUID()
        let second = try await trashedWorkspace(of: fixture, layout: layout, through: client, batch: purged)
        try await deletes.keep(first.records, batch: undone, undo: .seconds(60))
        try await deletes.keep(second.records, batch: purged, undo: .seconds(60))

        // Undo brings the first back, the client's purge erases the second, neither told as the host's own purge.
        #expect(await deletes.restore(first.records).isEmpty)
        #expect(try await host.disk.size(of: first.workspace.appending(path: "README.md")) != nil)
        let erased = await deletes.purge(second.records, teardown: .skip)
        #expect(erased.failures.isEmpty && erased.erased.count == second.records.count, "\(erased)")
        let later = UUID()
        let third = try await trashedWorkspace(of: fixture, layout: layout, through: client, batch: later)
        try await deletes.keep(third.records, batch: later, undo: .milliseconds(100))
        #expect(try await Self.nextPurge(of: [undone, purged, later], &deliveries) == [later])
        #expect(try await host.disk.size(of: first.workspace.appending(path: "README.md")) != nil)
        await client.disconnect()
    }

    @Test
    func theKeeperForgetsADeleteOnceAClientUndoesOrPurgesIt() async throws {
        let host = InProcessHost()
        let client = client(of: host)
        let (fixture, layout) = try await trashProject(on: host, with: client)
        let trash = EngineTrash(remover: HostWorkspaceMaker(client: client), told: { _ in })
        let undone = UUID()
        let first = try await trashedWorkspace(of: fixture, layout: layout, through: client, batch: undone)
        let purged = UUID()
        let second = try await trashedWorkspace(of: fixture, layout: layout, through: client, batch: purged)
        await trash.keep(first.records, batch: undone)
        await trash.keep(second.records, batch: purged)
        #expect(await trash.keeps(undone))
        #expect(await trash.offersUndo(of: first.workspace))

        // Its timer then finds nothing to purge: what came back or went stays as it is.
        #expect(await trash.restore(first.records).isEmpty)
        #expect(await !trash.keeps(undone))
        #expect(await !trash.offersUndo(of: first.workspace))
        let erased = await trash.purge(second.records, teardown: .skip, runs: .inline)
        #expect(erased.erased.count == second.records.count, "\(erased)")
        #expect(await !trash.keeps(purged))
        await trash.stop()
        await client.disconnect()
    }
}
