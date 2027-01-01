import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// The removal of an agent's merged child (`workspace.mergedChildren`): every host reads whether the child is merged
/// and removes it from what it read itself — a server with no client once the agent's turn ends there, a client's
/// check as the client tells whether its tabs there hold only idle agents.
extension HostSuites.HostConformanceTests {
    /// An agent's child of the main checkout with one commit of its own merged into main, whose agent `own` works
    /// there, placed and launched by `client`.
    private struct MergedChildFixture {
        var workspace: URL
        var layout: WorktreeLayout
        var fixture: GitFixture
        var branch: String
    }

    private static let mergeIdentity = ["-c", "user.name=t", "-c", "user.email=t@t"]

    private func mergedChild(on host: any HostUnderTest, with client: HostClient, merged: Bool = true) async throws
        -> MergedChildFixture
    {
        try await client.connect(over: try await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let maker = HostWorkspaceMaker(client: client)
        let layout = try await maker.layout(
            for: fixture.repository,
            root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        var options = WorkspaceOptions(base: "main")
        options.createdBy = .agent
        options.paneID = "parent"
        let workspace = try await maker.create(
            options,
            in: fixture.repository,
            layout: layout,
            preferences: ProjectPreferences(root: fixture.repository),
            events: { _ in }
        ).workspace.path
        _ = try await client.call(
            .agentPlace,
            AgentPlacement(
                agentID: "own",
                workspace: AgentWorkspace(
                    project: fixture.repository.path(percentEncoded: false),
                    folder: workspace.path(percentEncoded: false)
                )
            )
        )
        _ = try await client.call(
            .agentTurn,
            AgentTurnParams(agentID: "own", fact: .launched(withPrompt: false, session: Self.firstSession))
        )
        try await postHook("UserPromptSubmit", agent: "own", session: Self.firstSession, #","prompt":"Go""#, to: host)
        try await host.disk.write([(file: workspace.appending(path: "work.txt"), data: Data("work\n".utf8))])
        _ = try await host.disk.run(["git", "add", "work.txt"], in: workspace)
        _ = try await host.disk.run(["git"] + Self.mergeIdentity + ["commit", "-qm", "work"], in: workspace)
        let branch = try await host.disk.run(["git", "branch", "--show-current"], in: workspace).output
            .trimming(.whitespacesAndNewlines)
        if merged {
            _ = try await host.disk.run(
                ["git"] + Self.mergeIdentity + ["merge", "--no-ff", "-qm", "Merge work", branch],
                in: fixture.repository
            )
        }
        return MergedChildFixture(workspace: workspace, layout: layout, fixture: fixture, branch: branch)
    }

    /// The ask of the check of the child `made` holds, its tabs there idle or not.
    private static func check(_ made: MergedChildFixture, idle: Bool, branch: BranchChoice = .ifMerged)
        -> MergedChildrenRequest
    {
        let told = DeleteTold(
            name: "child",
            toolName: "child",
            mergedTip: nil,
            agentFilesBaseName: nil,
            preferences: ProjectPreferences(root: made.fixture.repository),
            branchChoice: branch
        )
        return MergedChildrenRequest(
            project: made.fixture.repository,
            layout: made.layout,
            children: [MergedChildTold(workspace: made.workspace, told: told, idle: idle)]
        )
    }

    @Test(arguments: HostKind.allCases)
    func aMergedChildGoesToTheTrashOnceItsAgentsTurnEndsWithNoClient(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergedChild(on: host, with: client)
            await client.disconnect()
            let readme = made.workspace.appending(path: "README.md")
            #expect(try await host.disk.size(of: readme) != nil)
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            #expect(await eventually { (try? await host.disk.size(of: readme)) == .some(nil) })
            let again = self.client(of: host)
            try await again.connect(over: try await host.connect())
            let trashed = await HostWorkspaceMaker(client: again).trashedWorktrees(
                root: made.fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
                projects: [made.fixture.repository]
            )
            #expect(trashed.contains { $0.originalPath == made.workspace.path(percentEncoded: false) }, "\(trashed)")
            // Its branch goes only at the purge, while main still holds it.
            let branches = try await host.disk.run(
                ["git", "branch", "--list", made.branch],
                in: made.fixture.repository
            )
            #expect(!branches.output.isEmpty)
            await again.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func aClientsCheckFindsTheChildMergedAndRemovesItOnceTheClientRetiredItsTabs(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergedChild(on: host, with: client)
            let deletes = HostWorkspaceDeletes(client: client)
            // A client that has the project open, following its list, asks for its own checks: the host's own waits.
            _ = try await HostWorktrees(client: client).list(of: made.fixture.repository, layout: made.layout)
            var news = try await mergedFollowing(through: client)
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            let checked = Task { try await deletes.mergedChildren(Self.check(made, idle: true)) }
            guard case .retiring(let retiring)? = try await Self.nextMergedDelete(&news) else {
                Issue.record("expected the ask before the folders go")
                return
            }
            #expect(retiring.mergedInto?.branch == "main")
            #expect(retiring.folders.map(PathKey.normalized) == [PathKey.normalized(made.workspace)])
            await deletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
            guard case .ended(let ended)? = try await Self.nextMergedDelete(&news),
                case .removed(let result, _) = ended.outcome
            else {
                Issue.record("expected the removal")
                return
            }
            #expect(ended.mergedInto?.branch == "main")
            #expect(!result.stopped)
            let answer = try await checked.value
            #expect(answer.merged.map { PathKey.normalized($0.worktree) } == [PathKey.normalized(made.workspace)])
            #expect(try await host.disk.size(of: made.workspace.appending(path: "README.md")) == nil)
            await client.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases, [BranchChoice.keep, .ifMerged])
    func aMergedChildsBranchGoesAsSettingsSay(kind: HostKind, branch: BranchChoice) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergedChild(on: host, with: client)
            let deletes = HostWorkspaceDeletes(client: client)
            _ = try await HostWorktrees(client: client).list(of: made.fixture.repository, layout: made.layout)
            var news = try await mergedFollowing(through: client)
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            let checked = Task { try await deletes.mergedChildren(Self.check(made, idle: true, branch: branch)) }
            guard case .retiring(let retiring)? = try await Self.nextMergedDelete(&news) else {
                Issue.record("expected the ask before the folders go")
                return
            }
            await deletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
            guard case .ended(let ended)? = try await Self.nextMergedDelete(&news),
                case .removed(let result, _) = ended.outcome
            else {
                Issue.record("expected the removal")
                return
            }
            _ = try await checked.value
            #expect(result.trashed.map(\.deleteBranch) == [branch == .keep ? nil : .force])
            await client.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func aMergedChildOfAProjectNoClientHasOpenGoesByTheHostsOwnCheck(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergedChild(on: host, with: client)
            // A connected Mac follows the workspaces but never opened this project, so it asks for no check of it: the
            // host checks by itself once the agent's turn ends, and asks the Mac before the folder goes.
            var news = try await mergedFollowing(through: client)
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            guard case .retiring(let retiring)? = try await Self.nextMergedDelete(&news) else {
                Issue.record("expected the ask before the folders go")
                return
            }
            #expect(retiring.mergedInto?.branch == "main")
            await HostWorkspaceDeletes(client: client).retired(DeleteRetiredParams(id: retiring.id, kept: nil))
            guard case .ended(let ended)? = try await Self.nextMergedDelete(&news),
                case .removed = ended.outcome
            else {
                Issue.record("expected the removal")
                return
            }
            #expect(try await host.disk.size(of: made.workspace.appending(path: "README.md")) == nil)
            await client.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func aChildTheClientKeepsOrOneNotMergedStays(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergedChild(on: host, with: client, merged: false)
            let deletes = HostWorkspaceDeletes(client: client)
            // Not merged: ahead of main by its commit, nothing found.
            let ahead = try await deletes.mergedChildren(Self.check(made, idle: true))
            #expect(ahead.merged.isEmpty)
            #expect(ahead.ahead[PathKey.normalized(made.workspace)] == 1)
            _ = try await host.disk.run(
                ["git"] + Self.mergeIdentity + ["merge", "--no-ff", "-qm", "Merge work", made.branch],
                in: made.fixture.repository
            )
            // Merged, but the client's tabs there hold more than idle agents: found, and it stays.
            let kept = try await deletes.mergedChildren(Self.check(made, idle: false))
            #expect(kept.merged.map(\.tip).count == 1)
            #expect(try await host.disk.size(of: made.workspace.appending(path: "README.md")) != nil)
            // Merged and idle, but uncommitted work there keeps it too.
            try await host.disk.write([(file: made.workspace.appending(path: "wip.txt"), data: Data("wip\n".utf8))])
            let dirty = try await deletes.mergedChildren(Self.check(made, idle: true))
            #expect(dirty.merged.count == 1)
            #expect(try await host.disk.size(of: made.workspace.appending(path: "README.md")) != nil)
            await client.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func aNewChildInTheFolderOfARemovedOneThatWasAheadIsNotTakenForMerged(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergedChild(on: host, with: client, merged: false)
            let deletes = HostWorkspaceDeletes(client: client)
            let ahead = try await deletes.mergedChildren(Self.check(made, idle: true))
            #expect(ahead.ahead[PathKey.normalized(made.workspace)] == 1)
            _ = try await host.disk.run(
                ["git", "worktree", "remove", "--force", made.workspace.path(percentEncoded: false)],
                in: made.fixture.repository
            )
            _ = try await host.disk.run(["git", "merge", "--ff-only", "-q", made.branch], in: made.fixture.repository)
            _ = try await host.disk.run(["git", "branch", "-d", "-q", made.branch], in: made.fixture.repository)
            var options = WorkspaceOptions(base: "main")
            options.name = made.workspace.lastPathComponent
            options.createdBy = .agent
            options.paneID = "parent"
            let again = try await HostWorkspaceMaker(client: client).create(
                options,
                in: made.fixture.repository,
                layout: made.layout,
                preferences: ProjectPreferences(root: made.fixture.repository),
                events: { _ in }
            ).workspace.path
            try #require(PathKey.normalized(again) == PathKey.normalized(made.workspace))

            let fresh = try await deletes.mergedChildren(Self.check(made, idle: true))
            #expect(fresh.merged.isEmpty)
            #expect(fresh.ahead[PathKey.normalized(again)] == 0)
            #expect(try await host.disk.size(of: again.appending(path: "README.md")) != nil)
            await client.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func anAgentsCopyIsDeletedAsTheDialogShowedItMeasuredAgainstMain(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let fixture = try await repository(with: HostGitClient(client: client), on: host)
            let layout = try await HostWorkspaceMaker(client: client).layout(
                for: fixture.repository,
                root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
                inRepositoryFolder: ".worktrees",
                isRepository: true
            )
            // A subagent's copy as Claude Code makes it, merged into main already: its branch loses nothing.
            let copy = fixture.repository.appending(path: ".claude/worktrees/probe", directoryHint: .isDirectory)
            _ = try await host.disk.run(
                ["git", "worktree", "add", "-q", "-b", "worktree-probe", copy.path(percentEncoded: false), "main"],
                in: fixture.repository
            )
            let request = WorkspaceDeleteRequest(
                project: fixture.repository,
                layout: layout,
                workspace: copy,
                caller: "",
                told: DeleteTold(
                    name: "probe",
                    toolName: "probe",
                    mergedTip: nil,
                    agentFilesBaseName: nil,
                    preferences: ProjectPreferences(root: fixture.repository),
                    branchChoice: .keep
                )
            )
            let deletes = HostWorkspaceDeletes(client: client)
            guard case .facts(let shown) = try await deletes.facts(request) else {
                Issue.record("expected the dialog's facts")
                return
            }
            #expect(shown.target == "main")
            #expect(shown.unmergedCommits == 0)
            #expect(shown.snapshot.teardown == nil)
            let confirmed = DeleteConfirmation(
                key: shown.key,
                snapshot: shown.snapshot,
                lostAgentFiles: shown.lostAgentFiles,
                choice: shown.defaultChoice
            )
            let done = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60), confirmed: confirmed)
            guard case .removed(let result, _) = done.outcome else {
                Issue.record("expected the removal, got \(done.outcome)")
                return
            }
            #expect(
                result.trashed.map { PathKey.normalized(URL(filePath: $0.originalPath)) } == [PathKey.normalized(copy)]
            )
            #expect(done.target == "main")
            await client.disconnect()
        }
    }

    /// Follows the topic `workspaces` through `client` from the moment the host has the subscription on.
    private func mergedFollowing(through client: HostClient) async throws
        -> AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator
    {
        var deliveries = await client.events([.workspaces]).makeAsyncIterator()
        guard case .snapshot? = try await deliveries.next() else {
            Issue.record("expected the snapshot of the topic first")
            return deliveries
        }
        return deliveries
    }

    /// The next word of a Delete among `deliveries`, the topic's other events skipped; `nil` once they end.
    private static func nextMergedDelete(
        _ deliveries: inout AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator
    ) async throws -> DeleteNews? {
        while let delivery = try await deliveries.next() {
            guard case .event(let event) = delivery, case .delete(let news) = event.body else { continue }
            return news
        }
        return nil
    }
}
