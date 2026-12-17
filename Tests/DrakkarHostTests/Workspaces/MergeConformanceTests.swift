import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The Merge of a workspace of one repository (`workspace.merge.facts`, `workspace.merge`): every host reads it, checks
/// it, asks git and runs the Delete after it from what it read itself, a server with no client too.
extension HostSuites.HostConformanceTests {
    /// A workspace with one commit of its own, ready to merge into main.
    private struct Mergeable {
        var request: MergeRequest
        var fixture: GitFixture
        var branch: String
        var tip: String
    }

    private static let identity = ["-c", "user.name=t", "-c", "user.email=t@t"]

    /// A project with one workspace made by `client` whose commit writes `file`, with what a Merge of it needs;
    /// `caller` is the asking agent's pane, empty for the user's dialog.
    private func mergeable(
        on host: any HostUnderTest,
        with client: HostClient,
        caller: String,
        file: String = "work.txt"
    ) async throws -> Mergeable {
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
        try await host.disk.write([(file: workspace.appending(path: file), data: Data("work\n".utf8))])
        _ = try await host.disk.run(["git", "add", file], in: workspace)
        _ = try await host.disk.run(["git"] + Self.identity + ["commit", "-qm", "work"], in: workspace)
        let branch = try await host.disk.run(["git", "branch", "--show-current"], in: workspace).output
            .trimming(.whitespacesAndNewlines)
        let tip = try await host.disk.run(["git", "rev-parse", "HEAD"], in: workspace).output
            .trimming(.whitespacesAndNewlines)
        let told = DeleteTold(
            name: workspace.lastPathComponent,
            toolName: workspace.lastPathComponent,
            mergedTip: nil,
            agentFilesBaseName: nil,
            preferences: preferences,
            branchChoice: .ifMerged
        )
        let request = MergeRequest(
            project: fixture.repository,
            layout: layout,
            workspace: workspace,
            caller: caller,
            told: told
        )
        return Mergeable(request: request, fixture: fixture, branch: branch, tip: tip)
    }

    /// The facts the host reads for the Merge dialog.
    private func facts(_ request: MergeRequest, from deletes: HostWorkspaceDeletes) async throws -> MergeDialogFacts {
        guard case .facts(let facts) = try await deletes.mergeFacts(request) else {
            throw HostError.internal
        }
        return facts
    }

    @Test(arguments: HostKind.allCases)
    func theUsersMergeGoesByWhatTheDialogShowed(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergeable(on: host, with: client, caller: "")
            let deletes = HostWorkspaceDeletes(client: client)
            let shown = try await facts(made.request, from: deletes)
            #expect(shown.branch == made.branch)
            #expect(shown.into.branch == "main")
            #expect(shown.commits.map(\.subject) == ["work"])
            #expect(shown.tip == made.tip)
            #expect(shown.refusal == nil)
            // The agent commits once the dialog read it: the dialog showed another tip.
            _ = try await host.disk.run(
                ["git"] + Self.identity + ["commit", "-q", "--allow-empty", "-m", "later"],
                in: made.request.workspace
            )
            let confirmed = MergeConfirmation(key: shown.key, target: "main", agreed: [])
            let stale = MergeParams(
                request: made.request,
                way: .mergeCommit,
                message: shown.message,
                deleteAfter: false,
                delete: UUID(),
                confirmed: confirmed
            )
            let stopped = try await deletes.merge(stale, undo: .seconds(60))
            #expect(
                stopped.outcome
                    == .stopped(
                        MergeStop(
                            reason: "main or \(made.request.told.name) changed since the dialog opened. Open it again.",
                            closesDialog: true
                        )
                    )
            )
            let read = try await facts(made.request, from: deletes)
            var params = stale
            params.confirmed = MergeConfirmation(key: read.key, target: "main", agreed: [])
            let done = try await deletes.merge(params, undo: .seconds(60))
            guard case .merged(let went) = done.outcome else {
                Issue.record("expected the merge, got \(done.outcome)")
                return
            }
            let mainTip = try await host.disk.run(["git", "rev-parse", "main"], in: made.fixture.repository).output
                .trimming(.whitespacesAndNewlines)
            #expect(went.tip == read.tip)
            #expect(went.commit == mainTip)
            #expect(went.deleted == nil)
            #expect(try await host.disk.size(of: made.fixture.repository.appending(path: "work.txt")) != nil)
            await client.disconnect()
            withExtendedLifetime(made.fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func aSquashWithDeleteTakesTheBranchAtTheTipItSquashedOnlyTheUserSquashes(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            var made = try await mergeable(on: host, with: client, caller: "main")
            let deletes = HostWorkspaceDeletes(client: client)
            let agents = MergeParams(request: made.request, way: .squash, deleteAfter: true, delete: UUID())
            let refused = try await deletes.merge(agents, undo: .seconds(60))
            let reason = "Only the user squashes or rebases, in Review's Merge dialog."
            #expect(refused.outcome == .stopped(MergeStop(reason: reason)))
            made.request.caller = ""
            let shown = try await facts(made.request, from: deletes)
            // A message of its own: the squash of the branch's one commit with that commit's subject, author and second
            // would be the very same commit, main would then hold the branch and its Delete would rightly take it as
            // merged.
            let params = MergeParams(
                request: made.request,
                way: .squash,
                squashMessage: "Squash the work",
                deleteAfter: true,
                delete: UUID(),
                confirmed: MergeConfirmation(key: shown.key, target: "main", agreed: [])
            )
            let done = try await deletes.merge(params, undo: .seconds(60))
            guard case .merged(let went) = done.outcome, let deleted = went.deleted,
                case .removed(let result, _) = deleted.outcome
            else {
                Issue.record("expected the merge and its Delete, got \(done.outcome)")
                return
            }
            #expect(result.trashed.map(\.originalPath) == [made.request.workspace.path(percentEncoded: false)])
            // The host measured the squash itself: the branch goes with `-D` at the purge, only at the squashed tip.
            #expect(result.trashed.map(\.deleteBranch) == [.force])
            #expect(result.trashed.map(\.mergedInto) == ["main"])
            await client.disconnect()
            withExtendedLifetime(made.fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func aMergeItsAskerStoppedMergesNothingAndAStopOfAnotherChangesNothing(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergeable(on: host, with: client, caller: "")
            let deletes = HostWorkspaceDeletes(client: client)
            let shown = try await facts(made.request, from: deletes)
            let head = try await host.disk.run(["git", "rev-parse", "main"], in: made.fixture.repository).output
            var params = MergeParams(
                request: made.request,
                way: .mergeCommit,
                message: shown.message,
                deleteAfter: true,
                delete: UUID(),
                confirmed: MergeConfirmation(key: shown.key, target: "main", agreed: []),
                id: UUID()
            )
            // The stop comes before its merge: the two calls go side by side.
            await deletes.stopMerge(try #require(params.id))
            let stopped = try await deletes.merge(params, undo: .seconds(60))
            #expect(stopped.outcome == .stopped(WorkspaceMerger.stoppedByAsker))
            #expect(
                try await host.disk.run(["git", "rev-parse", "main"], in: made.fixture.repository).output == head
            )
            #expect(try await host.disk.size(of: made.request.workspace.appending(path: "work.txt")) != nil)
            await deletes.stopMerge(UUID())
            params.id = UUID()
            guard case .merged(let went) = try await deletes.merge(params, undo: .seconds(60)).outcome else {
                Issue.record("expected the merge nobody stopped")
                return
            }
            #expect(went.tip == made.tip)
            await client.disconnect()
            withExtendedLifetime(made.fixture) {}
        }
    }

    @Test func aStopThatComesWhileTheChecksRunIsTakenRightBeforeGitAndNotAfter() async throws {
        let host = InProcessHost()
        let client = client(of: host)
        let made = try await mergeable(on: host, with: client, caller: "")
        let deletes = HostWorkspaceDeletes(client: client)
        let shown = try await facts(made.request, from: deletes)
        let head = try await host.disk.run(["git", "rev-parse", "main"], in: made.fixture.repository).output
        let params = MergeParams(
            request: made.request,
            way: .mergeCommit,
            message: shown.message,
            deleteAfter: false,
            delete: UUID(),
            confirmed: MergeConfirmation(key: shown.key, target: "main", agreed: [])
        )
        let merger = await host.engine.merger
        // The last check before git asks whether an agent works in the main checkout: the asker stops meanwhile.
        let stop = Mutex(false)
        let stopping = WorkspaceMerger.Agents(busy: { _, _ in
            stop.withLock { $0 = true }
            return []
        })
        let ran = await merger.run(params, agents: stopping) { stop.withLock { $0 } }
        #expect(ran.done.outcome == .stopped(WorkspaceMerger.stoppedByAsker))
        #expect(try await host.disk.run(["git", "rev-parse", "main"], in: made.fixture.repository).output == head)
        // Past git a stop changes nothing: the merge goes on and tells how it went.
        let calls = Mutex(0)
        let late = WorkspaceMerger.Agents(busy: { _, _ in
            calls.withLock { $0 += 1 }
            return []
        })
        let went = await merger.run(params, agents: late) { calls.withLock { $0 } > 1 }
        guard case .merged = went.done.outcome else {
            Issue.record("expected the merge, got \(went.done.outcome)")
            return
        }
        await client.disconnect()
        withExtendedLifetime(made.fixture) {}
    }

    @Test(arguments: HostKind.allCases)
    func anAgentsMergeWaitsForAnotherClientsDialogAboutTheWorkspace(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergeable(on: host, with: client, caller: "main")
            let deletes = HostWorkspaceDeletes(client: client)
            let other = self.client(of: host)
            try await other.connect(over: try await host.connect())
            let others = HostWorkspaceDeletes(client: other)
            // The asking client's own dialogs it checks itself.
            try await deletes.tell(dialogs: [PathKey.normalized(made.request.workspace): "Merge"])
            try await others.tell(dialogs: [PathKey.normalized(made.request.workspace): "Delete"])
            let params = MergeParams(request: made.request, way: .mergeCommit, deleteAfter: false, delete: UUID())
            let refused = try await deletes.merge(params, undo: .seconds(60))
            let reason = WorkspaceHold.openDialog("Delete").sentence(of: made.request.told.name)
            #expect(refused.outcome == .stopped(MergeStop(reason: reason)))
            try await others.tell(dialogs: [:])
            guard case .merged = try await deletes.merge(params, undo: .seconds(60)).outcome else {
                Issue.record("expected the merge once the other client's dialog closed")
                return
            }
            await other.disconnect()
            await client.disconnect()
            withExtendedLifetime(made.fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func anAgentsMergeRefusesUncommittedWorkAndStopsOnConflicts(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await mergeable(on: host, with: client, caller: "main", file: "README.md")
            let deletes = HostWorkspaceDeletes(client: client)
            let name = made.request.told.name
            let params = MergeParams(request: made.request, way: .mergeCommit, deleteAfter: false, delete: UUID())
            let note = made.request.workspace.appending(path: "note.txt")
            try await host.disk.write([(file: note, data: Data("note\n".utf8))])
            let refused = try await deletes.merge(params, undo: .seconds(60))
            let reason = "\(name) has uncommitted changes: note.txt. Commit them first."
            #expect(refused.outcome == .stopped(MergeStop(reason: reason)))
            _ = try await host.disk.run(["rm", note.path(percentEncoded: false)], in: made.request.workspace)
            // main changes the same file meanwhile.
            let readme = made.fixture.repository.appending(path: "README.md")
            try await host.disk.write([(file: readme, data: Data("main\n".utf8))])
            _ = try await host.disk.run(
                ["git"] + Self.identity + ["commit", "-qam", "main's own"],
                in: made.fixture.repository
            )
            let done = try await deletes.merge(params, undo: .seconds(60))
            guard case .conflicted(let files, let withUncommitted, _, _) = done.outcome else {
                Issue.record("expected the conflict, got \(done.outcome)")
                return
            }
            #expect(files == [ConflictFile(path: "README.md", conflicts: 1)])
            #expect(!withUncommitted)
            let head = try await host.disk.run(["git", "log", "-1", "--format=%s"], in: made.fixture.repository).output
            #expect(head.trimming(.whitespacesAndNewlines) == "main's own")
            await client.disconnect()
            withExtendedLifetime(made.fixture) {}
        }
    }
}
