import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// The Delete a merge asked for (`workspace.delete` with `merged`): every host checks it against what the merge read
/// and runs it from what it reads itself, a server with no client too.
extension HostSuites.HostConformanceTests {
    /// What a Delete after a merge needs, with the repository it runs in.
    private struct Merged {
        var request: WorkspaceDeleteRequest
        var merged: AfterMerge
        var fixture: GitFixture
    }

    /// A project with one workspace made by `client`, whose commit went into main by `squash` or a merge commit, with
    /// what a Delete of it after that merge needs.
    private func mergedWorkspace(on host: any HostUnderTest, with client: HostClient, squash: Bool = false)
        async throws -> Merged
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
        let identity = ["-c", "user.name=t", "-c", "user.email=t@t"]
        try await host.disk.write([(file: workspace.appending(path: "work.txt"), data: Data("work\n".utf8))])
        _ = try await host.disk.run(["git", "add", "work.txt"], in: workspace)
        _ = try await host.disk.run(["git"] + identity + ["commit", "-qm", "work"], in: workspace)
        let branch = try await host.disk.run(["git", "branch", "--show-current"], in: workspace).output
            .trimming(.whitespacesAndNewlines)
        let tip = try await host.disk.run(["git", "rev-parse", "HEAD"], in: workspace).output
            .trimming(.whitespacesAndNewlines)
        if squash {
            _ = try await host.disk.run(["git", "merge", "--squash", "-q", branch], in: fixture.repository)
            _ = try await host.disk.run(["git"] + identity + ["commit", "-qm", "Squashed"], in: fixture.repository)
        } else {
            _ = try await host.disk.run(
                ["git"] + identity + ["merge", "--no-ff", "-qm", "Merge work", branch],
                in: fixture.repository
            )
        }
        let told = DeleteTold(
            name: workspace.lastPathComponent,
            toolName: workspace.lastPathComponent,
            mergedTip: tip,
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
        let merged = AfterMerge(target: "main", squashed: squash, tip: tip, commits: 1, agreed: [], byUser: false)
        return Merged(request: request, merged: merged, fixture: fixture)
    }

    @Test(arguments: HostKind.allCases)
    func anAgentsMergedWorkspaceGoesWithItsBranchWithNoClient(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergedWorkspace(on: host, with: client)
            let (request, merged, fixture) = (made.request, made.merged, made.fixture)
            let done = try await HostWorkspaceDeletes(client: client).deleteNow(
                request,
                id: UUID(),
                undo: .seconds(60),
                merged: merged
            )
            guard case .removed(let result, _) = done.outcome else {
                Issue.record("expected the removal, got \(done.outcome)")
                return
            }
            #expect(result.trashed.map(\.originalPath) == [request.workspace.path(percentEncoded: false)])
            #expect(done.target == "main")
            #expect(done.keptBranch == nil)
            // The branch goes at the purge, once Undo is over: `-d`, as main holds its commits.
            #expect(result.trashed.map(\.deleteBranch) == [.merged])
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func whatChangedSinceTheMergeReadItKeepsTheWorkspace(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergedWorkspace(on: host, with: client)
            let (request, merged, fixture) = (made.request, made.merged, made.fixture)
            let deletes = HostWorkspaceDeletes(client: client)
            // The agent writes a file once its merge went in: it has no say over losing it.
            let late = request.workspace.appending(path: "late.txt")
            try await host.disk.write([(file: late, data: Data("late\n".utf8))])
            let agents = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60), merged: merged)
            #expect(agents.outcome == .kept(DeleteRefusal(reason: "Uncommitted files: late.txt.")))
            // The user merged it in the Merge dialog, which listed no such file: it is new to them too.
            var byUser = merged
            byUser.byUser = true
            let users = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60), merged: byUser)
            guard case .kept(let refusal) = users.outcome else {
                Issue.record("expected the workspace to stay, got \(users.outcome)")
                return
            }
            #expect(refusal.reason.contains("late.txt"), "\(refusal.reason)")
            // Measured against another branch than the one the merge went into.
            var elsewhere = merged
            elsewhere.target = "release"
            let moved = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60), merged: elsewhere)
            #expect(moved.outcome == .kept(DeleteRefusal(reason: "Where it merges changed meanwhile.")))
            #expect(try await host.disk.size(of: request.workspace.appending(path: "work.txt")) != nil)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func aSquashedBranchGoesAtTheTipThatWasSquashedOnly(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergedWorkspace(on: host, with: client, squash: true)
            let (request, merged, fixture) = (made.request, made.merged, made.fixture)
            let deletes = HostWorkspaceDeletes(client: client)
            // A commit since the squash is not in main.
            let identity = ["-c", "user.name=t", "-c", "user.email=t@t"]
            _ = try await host.disk.run(
                ["git"] + identity + ["commit", "-q", "--allow-empty", "-m", "later"],
                in: request.workspace
            )
            let kept = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60), merged: merged)
            guard case .kept = kept.outcome else {
                Issue.record("expected the workspace to stay, got \(kept.outcome)")
                return
            }
            _ = try await host.disk.run(["git", "reset", "-q", "--hard", "HEAD~1"], in: request.workspace)
            let done = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60), merged: merged)
            guard case .removed(let result, _) = done.outcome else {
                Issue.record("expected the removal, got \(done.outcome)")
                return
            }
            // The branch goes at the purge with `-D`, only while main still holds the squashed tip.
            #expect(result.trashed.map(\.deleteBranch) == [.force])
            #expect(result.trashed.map(\.mergedInto) == ["main"])
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }
}
