import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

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
            let layout = WorktreeLayout(root: nil, repoKey: "repo", legacyFolder: ".worktrees")
            let listed = try await worktrees.workspaces(of: fixture.repository, layout: layout)
            #expect(listed.entries.count == 1)

            // Made and removed with git itself, as in a terminal.
            let folder = fixture.root.appending(path: "by-hand", directoryHint: .isDirectory)
            try await fixture.git("worktree", "add", "-b", "by-hand", folder.path(percentEncoded: false))
            let created = try await Self.next(from: &deliveries)
            #expect(created?.kind == WorkspaceListEvent.Kind.created.rawValue)
            #expect(created?.told.workspace.lastPathComponent == "by-hand")
            #expect(created?.told.origin == nil)
            #expect(created?.told.project == fixture.repository)
            let after = try await worktrees.workspaces(of: fixture.repository, layout: layout)
            #expect(after.entries.map(\.worktree.path.lastPathComponent).contains("by-hand"))

            try await fixture.git("worktree", "remove", folder.path(percentEncoded: false))
            let removed = try await Self.next(from: &deliveries)
            #expect(removed?.kind == WorkspaceListEvent.Kind.removed.rawValue)
            #expect(removed?.told.workspace.lastPathComponent == "by-hand")
        }
    }

    /// The next event of a list's change, skipping the topic's others.
    private static func next(
        from deliveries: inout AsyncThrowingStream<EventDelivery, any Error>.Iterator
    ) async throws -> (kind: String, told: WorkspaceListEvent)? {
        while let delivery = try await deliveries.next() {
            guard case .event(let event) = delivery, WorkspaceListEvent.Kind(rawValue: event.kind) != nil else {
                continue
            }
            let told = try JSONDecoder().decode(WorkspaceListEvent.self, from: JSONEncoder().encode(event.payload))
            return (event.kind, told)
        }
        return nil
    }
}
