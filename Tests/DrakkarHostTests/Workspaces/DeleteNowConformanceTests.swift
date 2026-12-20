import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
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
            inRepositoryFolder: ".worktrees",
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
            if case .event(let event) = delivery, case .delete(.retiring(let retiring)) = event.body { return retiring }
        }
        return nil
    }

    /// The next end of a Delete among `deliveries`, the topic's other events skipped.
    private static func nextEnded(_ deliveries: inout AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator)
        async throws -> DeleteEnded?
    {
        while let delivery = try await deliveries.next() {
            if case .event(let event) = delivery, case .delete(.ended(let ended)) = event.body { return ended }
        }
        return nil
    }

    @Test(arguments: HostKind.allCases)
    func everyClientThatFollowsTheWorkspacesLearnsHowItEnded(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let asker = client(of: host)
            let (request, fixture) = try await workspaceToDelete(on: host, with: asker)
            let other = client(of: host)
            try await other.connect(over: try await host.connect())
            var news = await other.events([.workspaces]).makeAsyncIterator()
            guard case .snapshot? = try await news.next() else {
                Issue.record("expected the snapshot of the topic first")
                return
            }
            let id = UUID()
            async let asked = HostWorkspaceDeletes(client: asker).deleteNow(request, id: id, undo: .seconds(60))
            // The other client follows the workspaces: the host asks it before the folders go too.
            let retiring = try #require(try await Self.nextRetiring(&news))
            await HostWorkspaceDeletes(client: other).retired(DeleteRetiredParams(id: retiring.id, kept: nil))
            let ended = try #require(try await Self.nextEnded(&news))
            let done = try await asked
            #expect(ended.delete == id)
            #expect(ended.target == "main")
            #expect(PathKey.normalized(ended.workspace) == PathKey.normalized(request.workspace))
            // The same removal as the answer, its dates aside: an event's payload keeps them to the second.
            guard case .removed(let result, let batch) = ended.outcome, case .removed(_, let answered) = done.outcome
            else {
                Issue.record("expected the removal, got \(ended.outcome) and \(done.outcome)")
                return
            }
            #expect(batch == answered)
            #expect(result.trashed.map(\.originalPath) == [request.workspace.path(percentEncoded: false)])
            await other.disconnect()
            await asker.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func aClientThatLeavesBeforeItAnswersKeepsTheWorkspace(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let asker = client(of: host)
            let (request, fixture) = try await workspaceToDelete(on: host, with: asker)
            let leaving = client(of: host)
            try await leaving.connect(over: try await host.connect())
            var left = await leaving.events([.workspaces]).makeAsyncIterator()
            var news = await asker.events([.workspaces]).makeAsyncIterator()
            guard case .snapshot? = try await left.next(), case .snapshot? = try await news.next() else {
                Issue.record("expected the snapshot of the topic first")
                return
            }
            async let asked = HostWorkspaceDeletes(client: asker).deleteNow(request, id: UUID(), undo: .seconds(60))
            let retiring = try #require(try await Self.nextRetiring(&news))
            // The other client has the ask and leaves without an answer: its tabs there may be open still.
            _ = try #require(try await Self.nextRetiring(&left))
            await leaving.disconnect()
            await HostWorkspaceDeletes(client: asker).retired(DeleteRetiredParams(id: retiring.id, kept: nil))
            let done = try await asked
            let reason = "Drakkar did not answer whether its tabs there may close. Delete it from Review."
            #expect(done.outcome == .kept(DeleteRefusal(reason: reason)))
            #expect(try await host.disk.size(of: request.workspace.appending(path: "README.md")) != nil)
            await asker.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test("A client that keeps silent keeps the workspace once the engine's wait for it lapses, by the engine's clock")
    func theWaitForAnAnswerGoesByTheEnginesClock() async throws {
        let waits = HeldWaits()
        let host = InProcessHost(deleteParts: DeleteParts(afterRetireWait: waits.start))
        let asker = client(of: host)
        let (request, fixture) = try await workspaceToDelete(on: host, with: asker)
        let silent = client(of: host)
        try await silent.connect(over: await host.connect())
        var news = await silent.events([.workspaces]).makeAsyncIterator()
        guard case .snapshot? = try await news.next() else {
            Issue.record("expected the snapshot of the topic first")
            return
        }
        async let asked = HostWorkspaceDeletes(client: asker).deleteNow(request, id: UUID(), undo: .seconds(60))
        _ = try #require(try await Self.nextRetiring(&news))
        #expect(await eventually { waits.count == 1 })
        #expect(waits.durations == [HostEngine.retireWait])
        waits.lapse(0)
        let done = try await asked
        let reason = "Drakkar did not answer whether its tabs there may close. Delete it from Review."
        #expect(done.outcome == .kept(DeleteRefusal(reason: reason)))
        #expect(try await host.disk.size(of: request.workspace.appending(path: "README.md")) != nil)
        await silent.disconnect()
        await asker.disconnect()
        withExtendedLifetime(fixture) {}
    }

    @Test(arguments: HostKind.allCases)
    func theUsersDeleteRunsOnlyWhileNoRiskierThanItsDialogShowed(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            var (request, fixture) = try await workspaceToDelete(on: host, with: client)
            // The user asks, through no agent.
            request.caller = ""
            let workspace = request.workspace
            let readme = workspace.appending(path: "README.md")
            let deletes = HostWorkspaceDeletes(client: client)
            guard case .facts(let shown) = try await deletes.facts(request) else {
                Issue.record("expected the dialog's facts")
                return
            }
            #expect(shown.target == "main")
            #expect(shown.unmergedCommits == 0)
            #expect(shown.snapshot.targetMember.map { PathKey.normalized($0.path) } == PathKey.normalized(workspace))
            #expect(shown.defaultChoice == RemovalChoice(deleteBranch: .ifMerged))
            // A file written once the dialog read it: nothing goes, and the dialog shows what the host reads now.
            try await host.disk.write([(file: workspace.appending(path: "draft.txt"), data: Data("draft\n".utf8))])
            let confirmed = DeleteConfirmation(
                key: shown.key,
                snapshot: shown.snapshot,
                lostAgentFiles: shown.lostAgentFiles,
                choice: shown.defaultChoice
            )
            let changed = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60), confirmed: confirmed)
            let approval = try #require(changed.approval)
            #expect(approval.change == "New uncommitted files in \(workspace.lastPathComponent): draft.txt")
            #expect(approval.facts.snapshot.targetMember?.uncommitted == ["draft.txt"])
            #expect(try await host.disk.size(of: readme) != nil)
            // What the client says it showed is not what the host read for that key: nothing goes, nothing is asked.
            var forged = confirmed
            forged.snapshot = approval.facts.snapshot
            let refused = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60), confirmed: forged)
            #expect(refused.approval == nil)
            #expect(refused.outcome == .kept(DeleteRefusal(reason: "It changed while the Delete started. Try again.")))
            // Agreed to losing the file it shows now: it goes.
            let fresh = approval.facts
            let agreed = DeleteConfirmation(
                key: fresh.key,
                snapshot: fresh.snapshot,
                lostAgentFiles: fresh.lostAgentFiles,
                choice: fresh.snapshot.confirmingOwnWork(fresh.defaultChoice)
            )
            let done = try await deletes.deleteNow(request, id: UUID(), undo: .seconds(60), confirmed: agreed)
            guard case .removed(let result, _) = done.outcome else {
                Issue.record("expected the removal, got \(done.outcome)")
                return
            }
            #expect(result.trashed.map(\.originalPath) == [workspace.path(percentEncoded: false)])
            #expect(try await host.disk.size(of: readme) == nil)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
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
            let working = DeleteRefusal(.agentWorking, of: request.told.name)
            await deletes.retired(DeleteRetiredParams(id: retiring.id, refusal: working))
            let done = try await asked
            #expect(done.outcome == .kept(working))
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
            #expect(done.outcome == .kept(DeleteRefusal(.askersOwn, of: workspace.lastPathComponent)))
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
            #expect(
                uncommitted.outcome == .kept(DeleteRefusal(.uncommittedFiles(["draft.txt"]), of: request.told.name))
            )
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

    @Test(arguments: HostKind.allCases)
    func aCopyInsideThatTheClientHasATabInKeepsTheWorkspaceThoughNoPaneIsPlacedThere(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            var (request, fixture) = try await workspaceToDelete(on: host, with: client)
            let copy = request.workspace.appending(path: ".claude/worktrees/agent-a1", directoryHint: .isDirectory)
            let folder = copy.path(percentEncoded: false)
            _ = try await fixture.git("worktree", "add", "-q", "-b", "worktree-agent-a1", folder, "main")
            // The client's tab there, which it opened before the host was told of its pane.
            request.told.tabFolders = [PathKey.normalized(copy)]
            let done = try await HostWorkspaceDeletes(client: client).deleteNow(request, id: UUID(), undo: .seconds(60))
            let reason = "agent-a1 is open in a tab. Delete it from Review to confirm."
            #expect(done.outcome == .kept(DeleteRefusal(reason: reason)))
            #expect(try await host.disk.size(of: copy.appending(path: "README.md")) != nil)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }
}
