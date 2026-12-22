import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// `workspace.list` and the `workspaces` topic: every host follows a listed project on its own disk.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func workspaceListTellsWorktreesThatComeAndGoPastTheHost(kind: HostKind) async throws {
        // A host of its own: the journal of a shared one tells of other tests' changes too.
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let fixture = try await repository(with: HostGitClient(client: client), on: host)
            let worktrees = HostWorktrees(client: client)
            var deliveries = await client.events([.workspaces]).makeAsyncIterator()
            guard case .snapshot = try await deliveries.next() else {
                Issue.record("No snapshot first")
                return
            }
            // Never laid out on this host: the client tells the layout and lists again.
            let layout = WorktreeLayout(root: nil, repoKey: "repo", inRepositoryFolder: ".worktrees")
            let listed = try await worktrees.workspaces(of: fixture.repository, layout: layout)
            #expect(listed.entries.count == 1)

            // Made and removed with git itself, as in a terminal.
            let folder = fixture.root.appending(path: "by-hand", directoryHint: .isDirectory)
            try await fixture.git("worktree", "add", "-b", "by-hand", folder.path(percentEncoded: false))
            let created = try await Self.next(from: &deliveries)
            #expect(created?.kind == .created)
            #expect(created?.told.workspace.lastPathComponent == "by-hand")
            #expect(created?.told.origin == nil)
            #expect(created?.told.project == fixture.repository)
            let after = try await worktrees.workspaces(of: fixture.repository, layout: layout)
            #expect(after.entries.map(\.worktree.path.lastPathComponent).contains("by-hand"))

            try await fixture.git("worktree", "remove", folder.path(percentEncoded: false))
            // Read in the middle of the removal, the worktree may first show without its folder: changed.
            var removed = try await Self.next(from: &deliveries)
            while removed?.kind == .changed {
                removed = try await Self.next(from: &deliveries)
            }
            #expect(removed?.kind == .removed)
            #expect(removed?.told.workspace.lastPathComponent == "by-hand")
        }
    }

    @Test func aProjectNoClientFollowsIsWatchedNoMore() async throws {
        let host = InProcessHost()
        let client = client(of: host)
        try await client.connect(over: await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let layout = try await HostWorkspaceMaker(client: client).layout(
            for: fixture.repository,
            root: fixture.root.appending(path: "location", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let workspaces = layout.workspacesFolder(project: fixture.repository)
        try FileManager.default.createDirectory(at: workspaces, withIntermediateDirectories: true)
        for name in ["ws-1", "ws-2"] {
            try await fixture.git(
                "worktree",
                "add",
                "-b",
                name,
                workspaces.appending(path: name).path(percentEncoded: false)
            )
        }
        let worktrees = HostWorktrees(client: client)
        _ = try await worktrees.workspaces(of: fixture.repository, layout: layout)
        // The workspaces folder is one stream, its workspaces' `.git` in it.
        let followed = await host.engine.followedFolders(of: fixture.repository)
        #expect(followed[PathKey.real(standardizing: workspaces)] == .levels(2), "\(followed)")
        #expect(followed.count == 2, "\(followed)")

        // Closed in the client's window: the watches stop.
        await worktrees.unfollow(fixture.repository)
        #expect(await host.engine.followedFolders(of: fixture.repository).isEmpty)

        // Listed again and the client gone: they stop too.
        _ = try await worktrees.workspaces(of: fixture.repository, layout: layout)
        #expect(await !host.engine.followedFolders(of: fixture.repository).isEmpty)
        await client.disconnect()
        #expect(await eventually { await host.engine.followedFolders(of: fixture.repository).isEmpty })
    }

    @Test func aStoppedEngineWatchesNoProjectItFollowedForItsOwnWork() async throws {
        let host = InProcessHost()
        let client = client(of: host)
        try await client.connect(over: await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let layout = WorktreeLayout(root: nil, repoKey: "repo", inRepositoryFolder: ".worktrees")
        await host.engine.layOut(fixture.repository, as: layout)
        _ = try await host.engine.lists.list(fixture.repository, origin: EngineWork.workOrigin)
        #expect(await !host.engine.followedFolders(of: fixture.repository).isEmpty)

        await host.engine.stop()
        #expect(await host.engine.followedFolders(of: fixture.repository).isEmpty)
        _ = try await host.engine.lists.list(fixture.repository, origin: EngineWork.workOrigin)
        #expect(await host.engine.followedFolders(of: fixture.repository).isEmpty)
    }

    /// The next event of a list's change, skipping the topic's others.
    private static func next(
        from deliveries: inout AsyncThrowingStream<EventDelivery, any Error>.Iterator
    ) async throws -> (kind: WorkspaceListEvent.Kind, told: WorkspaceListEvent)? {
        while let delivery = try await deliveries.next() {
            guard case .event(let event) = delivery, case .workspaceListed(let kind, let told) = event.body else {
                continue
            }
            return (kind, told)
        }
        return nil
    }
}
