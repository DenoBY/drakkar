import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// A Delete an agent asks for of a workspace other than its own (`workspace.delete`): every host checks and runs it
/// now from what it reads itself, a server with no client too; a client that follows the workspaces retires its tabs
/// first, knowing the ask as its own Delete's.
extension HostSuites.HostConformanceTests {
    /// A project with one workspace made by `client`, with what a Delete of it asked by the agent `main` of the main
    /// checkout needs.
    private func workspaceToDelete(on host: any HostUnderTest, with client: HostClient) async throws
        -> (request: WorkspaceDeleteRequest, fixture: GitFixture)
    {
        try await client.connect(over: try await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let maker = HostWorkspaceMaker(client: client)
        let layout = try await maker.layout(
            for: fixture.repository,
            root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
            legacyFolder: ".worktrees",
            isRepository: true
        )
        let preferences = ProjectPreferences(root: fixture.repository)
        let workspace = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: fixture.repository,
            layout: layout,
            preferences: preferences,
            events: { _ in }
        ).workspace.path
        let told = DeleteTold(
            name: workspace.lastPathComponent,
            toolName: workspace.lastPathComponent,
            mergedTip: nil,
            agentFilesBaseName: nil,
            preferences: preferences,
            branchChoice: .ifMerged
        )
        let request = WorkspaceDeleteRequest(
            project: fixture.repository,
            layout: layout,
            workspace: workspace,
            caller: "main",
            told: told
        )
        return (request, fixture)
    }

    /// The next ask before a Delete's folders go among `deliveries`, the topic's other events skipped.
    private static func nextRetiring(_ deliveries: inout AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator)
        async throws -> DeleteRetiring?
    {
        while let delivery = try await deliveries.next() {
            guard case .event(let event) = delivery, event.kind == DeleteNews.retiringKind else { continue }
            let news = try JSONDecoder().decode(DeleteNews.self, from: JSONEncoder().encode(event.payload))
            if case .retiring(let retiring) = news { return retiring }
        }
        return nil
    }

    @Test(arguments: HostKind.allCases)
    func aWorkspaceGoesToTheTrashNowWithNoClientThatFollows(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let (request, fixture) = try await workspaceToDelete(on: host, with: client)
            let done = try await HostWorkspaceDeletes(client: client).deleteNow(request, id: UUID(), undo: .seconds(60))
            guard case .removed(let result, _) = done.outcome else {
                Issue.record("expected the removal, got \(done.outcome)")
                return
            }
            let workspace = request.workspace
            #expect(result.trashed.map(\.originalPath) == [workspace.path(percentEncoded: false)])
            #expect(done.folders.map(PathKey.normalized) == [PathKey.normalized(workspace)])
            #expect(done.target == "main")
            #expect(done.keptBranch == nil)
            #expect(done.stopped.isEmpty)
            #expect(try await host.disk.size(of: workspace.appending(path: "README.md")) == nil)
            // The keeper of the trash holds it for Undo.
            let failures = await HostWorkspaceDeletes(client: client).restore(result.trashed)
            #expect(failures.isEmpty, "\(failures)")
            #expect(try await host.disk.size(of: workspace.appending(path: "README.md")) != nil)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func theClientThatAskedRetiresItsTabsAsItsOwnOrKeepsTheWorkspace(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let (request, fixture) = try await workspaceToDelete(on: host, with: client)
            let deletes = HostWorkspaceDeletes(client: client)
            var news = await client.events([.workspaces]).makeAsyncIterator()
            guard case .snapshot? = try await news.next() else {
                Issue.record("expected the snapshot of the topic first")
                return
            }
            let id = UUID()
            async let asked = deletes.deleteNow(request, id: id, undo: .seconds(60))
            let retiring = try #require(try await Self.nextRetiring(&news))
            #expect(retiring.delete == id)
            #expect(retiring.folders.map(PathKey.normalized) == [PathKey.normalized(request.workspace)])
            // The folder is still there while the client answers.
            #expect(try await host.disk.size(of: request.workspace.appending(path: "README.md")) != nil)
            await deletes.retired(DeleteRetiredParams(id: retiring.id, kept: "An agent in it is working."))
            let done = try await asked
            #expect(done.outcome == .kept(DeleteRefusal(reason: "An agent in it is working.")))
            #expect(try await host.disk.size(of: request.workspace.appending(path: "README.md")) != nil)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func theAskingAgentsOwnWorkspaceIsNotDeletedNow(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let (request, fixture) = try await workspaceToDelete(on: host, with: client)
            let workspace = request.workspace
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(
                    agentID: "main",
                    workspace: AgentWorkspace(
                        project: fixture.repository.path(percentEncoded: false),
                        folder: workspace.path(percentEncoded: false)
                    )
                )
            )
            let done = try await HostWorkspaceDeletes(client: client).deleteNow(request, id: UUID(), undo: .seconds(60))
            let reason =
                "\(workspace.lastPathComponent) is the asking agent's own workspace: it goes once the agent's "
                + "turn ends."
            #expect(done.outcome == .kept(DeleteRefusal(reason: reason)))
            #expect(try await host.disk.size(of: workspace.appending(path: "README.md")) != nil)
            await client.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func commitsNotMergedOrUncommittedFilesKeepTheWorkspaceNow(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let (request, fixture) = try await workspaceToDelete(on: host, with: client)
            let workspace = request.workspace
            let deletes = HostWorkspaceDeletes(client: client)
            try await host.disk.write([(file: workspace.appending(path: "draft.txt"), data: Data("draft\n".utf8))])
            let uncommitted = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60))
            #expect(uncommitted.outcome == .kept(DeleteRefusal(reason: "Uncommitted files: draft.txt.")))
            _ = try await host.disk.run(["git", "add", "draft.txt"], in: workspace)
            _ = try await host.disk.run(
                ["git", "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "draft"],
                in: workspace
            )
            let unmerged = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60))
            let reason =
                "\(workspace.lastPathComponent) has 1 commit not merged into main. Ask the user to delete it from "
                + "Review, confirming the loss."
            #expect(unmerged.outcome == .kept(DeleteRefusal(reason: reason)))
            #expect(try await host.disk.size(of: workspace.appending(path: "README.md")) != nil)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }
}
