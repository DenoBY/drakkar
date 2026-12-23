import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// An agent's Delete of its own workspace (`workspace.deleteAfterTurn`): every host keeps it for the end of the agent's turn and
/// runs it from the hooks alone, a server with no client too; a client that follows the workspaces retires its tabs
/// first.
extension HostSuites.HostConformanceTests {
    /// A project with one workspace whose agent `own` works there, placed and launched by `client`, which asked to
    /// delete it: the host keeps the Delete for the end of the agent's turn.
    ///
    /// With `agentFiles`, the main checkout keeps `.claude/` out of git with ``skill`` in it, which the workspace syncs
    /// back to main.
    private func ownDeleteAsked(
        on host: any HostUnderTest,
        with client: HostClient,
        agentFiles: Bool = false
    ) async throws -> (workspace: URL, fixture: GitFixture) {
        try await client.connect(over: try await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        if agentFiles {
            try await fixture.write([(".gitignore", ".claude/\n"), (Self.skill, "one\n")])
            try await fixture.git("add", ".gitignore")
            try await fixture.git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "ignore")
        }
        let maker = HostWorkspaceMaker(client: client)
        let layout = try await maker.layout(
            for: fixture.repository,
            root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let preferences = ProjectPreferences(root: fixture.repository)
        let made = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: fixture.repository,
            layout: layout,
            preferences: preferences,
            events: { _ in }
        )
        let workspace = made.workspace.path
        let project = fixture.repository.path(percentEncoded: false)
        _ = try await client.call(
            .agentPlace,
            AgentPlacement(
                agentID: "own",
                workspace: AgentWorkspace(project: project, folder: workspace.path(percentEncoded: false))
            )
        )
        _ = try await client.call(
            .agentTurn,
            AgentTurnParams(agentID: "own", fact: .launched(withPrompt: false, session: Self.firstSession))
        )
        try await postHook(
            "UserPromptSubmit",
            agent: "own",
            session: Self.firstSession,
            #","prompt":"Wrap up""#,
            to: host
        )
        let told = DeleteTold(
            name: workspace.lastPathComponent,
            toolName: workspace.lastPathComponent,
            mergedTip: nil,
            agentFilesBaseName: agentFiles ? "main" : nil,
            preferences: preferences,
            branchChoice: .ifMerged
        )
        let answer = try await HostWorkspaceDeletes(client: client).delete(
            WorkspaceDeleteRequest(
                project: fixture.repository,
                layout: layout,
                workspace: workspace,
                caller: "own",
                told: told
            )
        )
        #expect(answer == .deferred(keptBranch: nil))
        return (workspace, fixture)
    }

    /// Follows the topic `workspaces` through `client` from the moment the host has the subscription on.
    private func following(through client: HostClient) async throws
        -> AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator
    {
        var deliveries = await client.events([.workspaces]).makeAsyncIterator()
        // The subscription starts with the topic's snapshot: the host tells it every event from then on.
        guard case .snapshot? = try await deliveries.next() else {
            Issue.record("expected the snapshot of the topic first")
            return deliveries
        }
        return deliveries
    }

    /// The next word of a Delete among `deliveries`, the topic's other events skipped; `nil` once they end.
    private static func nextDelete(_ deliveries: inout AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator)
        async throws -> DeleteNews?
    {
        while let delivery = try await deliveries.next() {
            guard case .event(let event) = delivery, case .delete(let news) = event.body else { continue }
            return news
        }
        return nil
    }

    @Test(arguments: HostKind.allCases)
    func ownWorkspaceGoesToTheTrashOnceItsAgentsTurnIsOverWithNoClient(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let (workspace, fixture) = try await ownDeleteAsked(on: host, with: client)
            await client.disconnect()
            #expect(try await host.disk.size(of: workspace.appending(path: "README.md")) != nil)
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            let readme = workspace.appending(path: "README.md")
            #expect(await eventually { (try? await host.disk.size(of: readme)) == .some(nil) })
            let again = self.client(of: host)
            try await again.connect(over: try await host.connect())
            let trashed = await HostWorkspaceMaker(client: again).trashedWorktrees(
                root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
                projects: [fixture.repository]
            )
            #expect(trashed.contains { $0.originalPath == workspace.path(percentEncoded: false) }, "\(trashed)")
            await again.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func theTaskInProgressThereGoesBackToTodoWithNoClient(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let (workspace, fixture) = try await ownDeleteAsked(on: host, with: client)
            await client.disconnect()
            for call in [
                #"{"name":"backlog_add","arguments":{"title":"Wrap up"}}"#,
                #"{"name":"backlog_update","arguments":{"number":1,"status":"in_progress"}}"#,
            ] {
                let body = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":\#(call)}"#
                let answer = try await postMCP(body, agent: "own", to: host)
                #expect(!answer.contains(#""isError":true"#), "\(answer)")
            }
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            let readme = workspace.appending(path: "README.md")
            #expect(await eventually { (try? await host.disk.size(of: readme)) == .some(nil) })
            let again = self.client(of: host)
            try await again.connect(over: try await host.connect())
            let storage = HostBacklogStorage(client: again)
            let project = PathKey.normalized(fixture.repository)
            #expect(await eventually { await storage.load(project: project)?.task(1)?.status == .todo })
            let task = await storage.load(project: project)?.task(1)
            #expect(task?.link == nil)
            #expect(task?.deletion?.workspace.path == PathKey.normalized(workspace))
            #expect(task?.deletion?.batch != nil)
            await again.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func aClientThatFollowsTheWorkspacesRetiresTheirTabsFirst(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let (workspace, fixture) = try await ownDeleteAsked(on: host, with: client)
            let deletes = HostWorkspaceDeletes(client: client)
            var news = try await following(through: client)
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            let asked = try await Self.nextDelete(&news)
            guard case .retiring(let retiring)? = asked else {
                Issue.record("expected the ask before the folders go, got \(String(describing: asked))")
                return
            }
            #expect(retiring.folders.map(PathKey.normalized) == [PathKey.normalized(workspace)])
            // The folder is still there while the client retires its tabs.
            #expect(try await host.disk.size(of: workspace.appending(path: "README.md")) != nil)
            await deletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
            guard case .ended(let ended)? = try await Self.nextDelete(&news),
                case .removed(let result, _) = ended.outcome
            else {
                Issue.record("expected the removal")
                return
            }
            #expect(!result.trashed.isEmpty)
            #expect(try await host.disk.size(of: workspace.appending(path: "README.md")) == nil)
            await client.disconnect()
            // The repository goes with its fixture.
            withExtendedLifetime(fixture) {}
        }
    }

    /// A synced agent file of the main checkout.
    private static let skill = ".claude/skills/build/SKILL.md"

    /// Runs `body` with a fresh host whose workspaces sync Claude's agent files, as a server's host and the app's do.
    private func withSyncingHost(_ kind: HostKind, _ body: (any HostUnderTest) async throws -> Void) async throws {
        guard kind == .inProcess else { return try await kind.withFreshHost { host, _ in try await body(host) } }
        try await body(InProcessHost(agents: AgentRegistry([ClaudeAgent.profile])))
    }

    @Test(arguments: HostKind.allCases)
    func theAgentFilesItCarriesAsItGoesAreTold(kind: HostKind) async throws {
        try await withSyncingHost(kind) { host in
            let client = client(of: host)
            let (workspace, fixture) = try await ownDeleteAsked(on: host, with: client, agentFiles: true)
            let deletes = HostWorkspaceDeletes(client: client)
            var news = try await following(through: client)
            // The agent edits the skill and commits its work, which goes into main before the turn ends.
            try await host.disk.write([
                (file: workspace.appending(path: Self.skill), data: Data("one\ntwo\n".utf8)),
                (file: workspace.appending(path: "work.txt"), data: Data("work\n".utf8)),
            ])
            _ = try await host.disk.run(["git", "add", "work.txt"], in: workspace)
            _ = try await host.disk.run(
                ["git", "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "work"],
                in: workspace
            )
            let branch = try await host.disk.run(["git", "branch", "--show-current"], in: workspace).output
                .trimming(.whitespacesAndNewlines)
            let identity = ["-c", "user.name=t", "-c", "user.email=t@t"]
            _ = try await host.disk.run(
                ["git"] + identity + ["merge", "--no-ff", "-qm", "Merge work", branch],
                in: fixture.repository
            )
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            guard case .retiring(let retiring)? = try await Self.nextDelete(&news) else {
                Issue.record("expected the ask before the folders go")
                return
            }
            await deletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
            guard case .ended(let ended)? = try await Self.nextDelete(&news),
                case .removed = ended.outcome
            else {
                Issue.record("expected the removal")
                return
            }
            #expect(ended.carried?.carry.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
            #expect(ended.carried.map { PathKey.normalized($0.base) } == PathKey.normalized(fixture.repository))
            #expect(ended.target == "main")
            #expect(
                try await host.disk.read(fixture.repository.appending(path: Self.skill)) == Data("one\ntwo\n".utf8)
            )
            await client.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func whatOnlyTheClientKnowsKeepsTheWorkspace(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let (workspace, fixture) = try await ownDeleteAsked(on: host, with: client)
            let deletes = HostWorkspaceDeletes(client: client)
            var news = try await following(through: client)
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            let asked = try await Self.nextDelete(&news)
            guard case .retiring(let retiring)? = asked else {
                Issue.record("expected the ask before the folders go, got \(String(describing: asked))")
                return
            }
            let opened = DeleteRefusal(.tabOpenedSinceAsked, of: workspace.lastPathComponent)
            await deletes.retired(DeleteRetiredParams(id: retiring.id, refusal: opened))
            guard case .ended(let ended)? = try await Self.nextDelete(&news) else {
                Issue.record("expected the end")
                return
            }
            #expect(ended.outcome == .kept(opened))
            #expect(try await host.disk.size(of: workspace.appending(path: "README.md")) != nil)
            await client.disconnect()
            // The repository goes with its fixture.
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func whereItMergesIsReadAgainOnceTheClientsAnswered(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let (workspace, fixture) = try await ownDeleteAsked(on: host, with: client)
            let deletes = HostWorkspaceDeletes(client: client)
            var news = try await following(through: client)
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            let asked = try await Self.nextDelete(&news)
            guard case .retiring(let retiring)? = asked else {
                Issue.record("expected the ask before the folders go, got \(String(describing: asked))")
                return
            }
            // While the client answers, the main checkout moves to another branch: the work is measured anew.
            try await fixture.git("checkout", "-q", "-b", "release")
            await deletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
            guard case .ended(let ended)? = try await Self.nextDelete(&news) else {
                Issue.record("expected the end")
                return
            }
            #expect(ended.outcome == .kept(DeleteRefusal(.targetChanged, of: workspace.lastPathComponent)))
            #expect(try await host.disk.size(of: workspace.appending(path: "README.md")) != nil)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func theUsersPromptDropsTheDeleteAndACommitSinceKeepsIt(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let (workspace, fixture) = try await ownDeleteAsked(on: host, with: client)
            let deletes = HostWorkspaceDeletes(client: client)
            var news = try await following(through: client)
            // The user's prompt ends the turn otherwise: the Delete waits no more.
            try await postHook(
                "UserPromptSubmit",
                agent: "own",
                session: Self.firstSession,
                #","prompt":"Wait""#,
                to: host
            )
            guard case .ended(let dropped)? = try await Self.nextDelete(&news) else {
                Issue.record("expected the drop")
                return
            }
            #expect(
                dropped.outcome == .kept(DeleteRefusal(reason: RemovalSnapshot.turnEndedUnfinished(agent: .claude)))
            )
            // Asked again, a commit made before the turn's end keeps it.
            let again = try await deletes.delete(
                WorkspaceDeleteRequest(
                    project: fixture.repository,
                    layout: try await HostWorkspaceMaker(client: client).layout(
                        for: fixture.repository,
                        root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
                        inRepositoryFolder: ".worktrees",
                        isRepository: true
                    ),
                    workspace: workspace,
                    caller: "own",
                    told: DeleteTold(
                        name: workspace.lastPathComponent,
                        toolName: workspace.lastPathComponent,
                        mergedTip: nil,
                        agentFilesBaseName: nil,
                        preferences: ProjectPreferences(root: fixture.repository),
                        branchChoice: .ifMerged
                    )
                )
            )
            #expect(again == .deferred(keptBranch: nil))
            try await host.disk.write([(file: workspace.appending(path: "late.txt"), data: Data("late\n".utf8))])
            _ = try await host.disk.run(["git", "add", "late.txt"], in: workspace)
            _ = try await host.disk.run(
                ["git", "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "late"],
                in: workspace
            )
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            guard case .ended(let kept)? = try await Self.nextDelete(&news) else {
                Issue.record("expected the end")
                return
            }
            #expect(kept.outcome == .kept(DeleteRefusal(reason: "1 commit is not in main.")))
            #expect(try await host.disk.size(of: workspace.appending(path: "README.md")) != nil)
            await client.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func aChildsWorkIsMeasuredAgainstItsParentsBranchByTheHostItself(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let fixture = try await repository(with: HostGitClient(client: client), on: host)
            let maker = HostWorkspaceMaker(client: client)
            let layout = try await maker.layout(
                for: fixture.repository,
                root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
                inRepositoryFolder: ".worktrees",
                isRepository: true
            )
            let preferences = ProjectPreferences(root: fixture.repository)
            let parent = try await maker.create(
                WorkspaceOptions(base: "main", branch: "feature/form"),
                in: fixture.repository,
                layout: layout,
                preferences: preferences,
                events: { _ in }
            ).workspace.path
            let child = try await maker.create(
                WorkspaceOptions(base: "feature/form", parent: parent, parentBranch: "feature/form"),
                in: fixture.repository,
                layout: layout,
                preferences: preferences,
                events: { _ in }
            ).workspace.path
            // The child's commit is in neither its parent's branch nor main.
            try await host.disk.write([(file: child.appending(path: "child.txt"), data: Data("child\n".utf8))])
            _ = try await host.disk.run(["git", "add", "child.txt"], in: child)
            _ = try await host.disk.run(
                ["git", "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "child"],
                in: child
            )
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(
                    agentID: "own",
                    workspace: AgentWorkspace(
                        project: fixture.repository.path(percentEncoded: false),
                        folder: child.path(percentEncoded: false)
                    )
                )
            )
            let request = WorkspaceDeleteRequest(
                project: fixture.repository,
                layout: layout,
                workspace: child,
                caller: "own",
                told: DeleteTold(
                    name: child.lastPathComponent,
                    toolName: child.lastPathComponent,
                    mergedTip: nil,
                    agentFilesBaseName: nil,
                    preferences: preferences,
                    branchChoice: .ifMerged
                )
            )
            let deletes = HostWorkspaceDeletes(client: client)
            let unmerged = "\(child.lastPathComponent) has 1 commit not merged into feature/form"
            let lost = "\(unmerged). Ask the user to delete it from Review, confirming the loss."
            #expect(try await deletes.delete(request) == .refused(DeleteRefusal(reason: lost)))

            _ = try await host.disk.run(
                ["git", "merge", "--quiet", "--ff-only", child.lastPathComponent],
                in: fixture.repository
            )
            let held =
                "\(unmerged), the branch it merges into, but main has them all. Ask the user to delete it from Review."
            #expect(try await deletes.delete(request) == .refused(DeleteRefusal(reason: held)))
            await client.disconnect()
        }
    }
}
