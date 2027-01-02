import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Which tab's row an agent's copy stands under: copies made by the real `worktree-create` script from
/// the claude of one of two tabs, matched by the pane its marker names, then by the session.
@Suite("Agent copies under their tab", .serialized, .hangGuard)
@MainActor
struct CopyOwnerTests {
    private static let firstSession = "3a651bcb-7015-4a40-884c-756d61ef59d2"
    private static let secondSession = "5d1c0b6e-1f2a-4b3c-9d4e-000000000002"

    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let first: TabModel
        let second: TabModel
        let scripts: WorktreeHooks.Paths

        func pane(of tab: TabModel) throws -> PaneModel {
            try #require(tab.orderedPanes.first)
        }
    }

    /// Two shell tabs of the main checkout, each running a claude that reported its session.
    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let first = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)
        let second = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)
        let scripts = try WorktreeHooks.write(
            in: disk.base.appending(path: "support", directoryHint: .isDirectory)
        )
        let fixture = Fixture(disk: disk, project: project, first: first, second: second, scripts: scripts)
        try start(Self.firstSession, in: first, fixture)
        try start(Self.secondSession, in: second, fixture)
        return fixture
    }

    private func start(_ session: String, in tab: TabModel, _ fixture: Fixture) throws {
        let pane = try fixture.pane(of: tab)
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
    }

    /// Runs the hook as Claude Code does for `session`, from the pane `pane` when it names one, commits
    /// in the copy so nothing removes it, and lists it.
    private func makeCopy(
        _ fixture: Fixture,
        name: String,
        session: String,
        pane: PaneModel?
    ) async throws -> WorkspaceModel {
        var environment = fixture.project.worktrees.workspaceEnvironment(of: fixture.first)
        if let pane { environment[DrakkarEnvironment.agentID] = pane.agentID }
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": session, "cwd": fixture.disk.repo().path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": name,
        ])
        let result = try await fixture.disk.runner.run(
            ProcessRequest(
                executable: fixture.scripts.create.path(percentEncoded: false),
                environment: environment,
                input: input
            )
        )
        #expect(result.succeeded, "\(result.stderrText)")
        let path = URL(
            filePath: result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines),
            directoryHint: .isDirectory
        )
        try fixture.disk.write("work.txt", "\(name)\n", in: path)
        _ = try await fixture.disk.commitAll("work of \(name)", in: path)
        await fixture.project.refreshGit()
        let key = PathKey.normalized(path)
        return try #require(fixture.project.agentWorktrees.values.joined().first { PathKey.normalized($0.path) == key })
    }

    private func names(under tab: TabModel?, _ fixture: Fixture) -> [String] {
        fixture.project.agentCopies.agentWorktrees(under: fixture.project.main.path, tab: tab?.id).map(\.folderName)
    }

    @Test("The conversation that asked keeps the copy under its tab once it goes on in another than the marker's")
    func followsTheConversation() async throws {
        let fixture = try await fixture()
        let copy = try await makeCopy(
            fixture,
            name: "feat-pane",
            session: Self.firstSession,
            pane: try fixture.pane(of: fixture.second)
        )
        #expect(fixture.project.agentCopies.ownerTab(of: copy) === fixture.first)
        #expect(names(under: fixture.first, fixture) == ["feat-pane"])
        #expect(names(under: fixture.second, fixture).isEmpty)
        #expect(names(under: nil, fixture).isEmpty)
    }

    @Test("The pane keeps the copy under its tab after /clear gave the pane another session")
    func paneOutlivesClear() async throws {
        let fixture = try await fixture()
        let copy = try await makeCopy(
            fixture,
            name: "feat-clear",
            session: Self.secondSession,
            pane: try fixture.pane(of: fixture.second)
        )
        try start("7e6f5a4b-0000-4c3d-8e9f-000000000003", in: fixture.second, fixture)
        #expect(fixture.project.agentCopies.ownerTab(of: copy) === fixture.second)
    }

    @Test("A marker without a pane, as older ones, matches the tab by its session")
    func fallsBackToSession() async throws {
        let fixture = try await fixture()
        let copy = try await makeCopy(fixture, name: "feat-session", session: Self.firstSession, pane: nil)
        #expect(copy.record.requester.pane == nil)
        #expect(fixture.project.agentCopies.ownerTab(of: copy) === fixture.first)
        #expect(names(under: fixture.first, fixture) == ["feat-session"])
        #expect(names(under: nil, fixture).isEmpty)
    }

    private func command(_ name: ClaudeHookEvent.Name, _ command: String, in tab: TabModel, _ fixture: Fixture) throws {
        let pane = try fixture.pane(of: tab)
        fixture.disk.app.handle(
            ClaudeHookEvent(
                name: name,
                sessionID: try #require(pane.sessionID),
                agentID: pane.agentID,
                toolName: "Bash",
                toolInput: .init(command: command)
            )
        )
    }

    private func addByHand(
        _ name: String,
        in folder: String = ".claude/worktrees",
        _ fixture: Fixture
    ) async throws -> URL {
        let path = fixture.disk.repo().appending(path: "\(folder)/\(name)", directoryHint: .isDirectory)
            .standardizedFileURL
        let added = try await fixture.disk.runner.run(
            ProcessRequest(
                executable: "/usr/bin/git",
                arguments: ["worktree", "add", "-b", name, path.path(percentEncoded: false)],
                currentDirectory: fixture.disk.repo()
            )
        )
        #expect(added.succeeded, "\(added.stderrText)")
        return path
    }

    @Test("A copy an agent adds with git worktree add stands under its tab, and has no marker")
    func addedByCommand() async throws {
        let fixture = try await fixture()
        let git = "cd /tmp && git -C . worktree add -b by-hand ../by-hand"
        try command(.preToolUse, git, in: fixture.second, fixture)
        _ = try await addByHand("by-hand", fixture)
        try command(.postToolUse, git, in: fixture.second, fixture)
        await fixture.project.refreshGit()
        #expect(names(under: fixture.second, fixture) == ["by-hand"])
        #expect(names(under: nil, fixture).isEmpty)
        let copy = try #require(fixture.project.agentWorktrees.values.joined().first)
        #expect(copy.record.id == nil)
        #expect(copy.record.createdBy == .user)

        let cleared = "7e6f5a4b-0000-4c3d-8e9f-000000000004"
        let pane = try fixture.pane(of: fixture.second)
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: cleared, agentID: pane.agentID, source: "clear")
        )
        #expect(pane.sessionID == cleared)
        #expect(names(under: fixture.second, fixture) == ["by-hand"])
        let kept = fixture.disk.app.preferences.preferences(for: fixture.project.project.root).copySessions
        #expect(kept.map { Array($0.values) } == [cleared])
    }

    @Test func aCopyWithoutAMarkerWorksWhileASubagentWorksInIt() async throws {
        let fixture = try await fixture()
        let git = "git worktree add -b beside ../beside"
        try command(.preToolUse, git, in: fixture.second, fixture)
        let path = try await addByHand("beside", in: "..", fixture)
        let neighbour = try await addByHand("beside-2", in: "..", fixture)
        try command(.postToolUse, git, in: fixture.second, fixture)
        await fixture.project.refreshGit()
        let copies = fixture.project.agentWorktrees.values.joined()
        let copy = try #require(copies.first { PathKey.normalized($0.path) == PathKey.normalized(path) })
        let other = try #require(copies.first { PathKey.normalized($0.path) == PathKey.normalized(neighbour) })
        let pane = try fixture.pane(of: fixture.first)
        func tell(_ name: ClaudeHookEvent.Name, tool: String? = nil, file: String? = nil) throws {
            fixture.disk.app.handle(
                ClaudeHookEvent(
                    name: name,
                    sessionID: try #require(pane.sessionID),
                    agentID: pane.agentID,
                    subagentID: "a1",
                    toolName: tool,
                    toolInput: file.map { .init(filePath: $0) }
                )
            )
        }
        fixture.disk.app.handle(
            ClaudeHookEvent(
                name: .stop,
                sessionID: Self.secondSession,
                agentID: try fixture.pane(of: fixture.second).agentID
            )
        )
        #expect(fixture.project.agentCopies.copyState(of: copy) == .clean)
        try tell(.subagentStart)
        try tell(.postToolUse, tool: "Edit", file: path.appending(path: "a/b.txt").path(percentEncoded: false))
        #expect(fixture.project.agentCopies.copyState(of: copy) == .working)
        #expect(fixture.project.agentCopies.copyState(of: other) == .clean)
        let record = AgentRecord(
            agentID: pane.agentID,
            sessionID: Self.firstSession,
            status: pane.status,
            usage: nil,
            at: Date()
        )
        fixture.disk.app.agentRuns.adoptAgentRecords([record])
        #expect(fixture.project.agentCopies.copyState(of: copy) == .clean)
        try tell(.postToolUse, tool: "Edit", file: path.appending(path: "c.txt").path(percentEncoded: false))
        #expect(fixture.project.agentCopies.copyState(of: copy) == .working)
        try tell(.subagentStop)
        #expect(fixture.project.agentCopies.copyState(of: copy) == .clean)
    }

    @Test("A copy an agent adds beside the repository stands under its tab")
    func addedOutsideAgentsFolders() async throws {
        let fixture = try await fixture()
        let git = "git worktree add -b beside ../beside"
        try command(.preToolUse, git, in: fixture.second, fixture)
        let path = try await addByHand("beside", in: "..", fixture)
        try command(.postToolUse, git, in: fixture.second, fixture)
        await fixture.project.refreshGit()
        #expect(names(under: fixture.second, fixture) == ["beside"])
        #expect(fixture.project.externalWorktrees.isEmpty)
        await fixture.project.refreshGit()
        #expect(names(under: fixture.second, fixture) == ["beside"])
        let kept = fixture.disk.app.preferences.preferences(for: fixture.project.project.root).copySessions
        #expect(kept == [PathKey.normalized(path): Self.secondSession])
    }

    @Test("A copy added from a tab in another copy, which has no row for copies, is listed under the main checkout")
    func addedFromAnotherCopy() async throws {
        let fixture = try await fixture()
        let outer = try await addByHand("outer", in: "..", fixture)
        await fixture.project.refreshGit()
        let listed = try #require(fixture.project.externalWorktrees.first)
        let tab = fixture.project.tabState.addTab(in: listed.path, kind: .shell, start: nil)
        try start("7e6f5a4b-0000-4c3d-8e9f-000000000007", in: tab, fixture)
        let git = "git worktree add -b inner ../inner"
        try command(.preToolUse, git, in: tab, fixture)
        _ = try await addByHand("inner", in: "..", fixture)
        try command(.postToolUse, git, in: tab, fixture)
        for _ in 0..<2 {
            await fixture.project.refreshGit()
            #expect(
                fixture.project.agentWorktrees[fixture.project.main.path]?.map(\.folderName).contains("inner") == true
            )
        }
        #expect(PathKey.normalized(listed.path) == PathKey.normalized(outer))
    }

    @Test("After a relaunch the copy finds its tab by the session kept, forgotten once the copy is gone")
    func addedBeforeRelaunch() async throws {
        let fixture = try await fixture()
        let path = try await addByHand("earlier", fixture)
        let root = fixture.project.project.root
        var entry = fixture.disk.app.preferences.preferences(for: root)
        entry.copySessions = [PathKey.normalized(path): Self.secondSession]
        fixture.disk.app.preferences.remember(entry)
        await fixture.project.refreshGit()
        #expect(names(under: fixture.second, fixture) == ["earlier"])

        let removed = try await fixture.disk.runner.run(
            ProcessRequest(
                executable: "/usr/bin/git",
                arguments: ["worktree", "remove", path.path(percentEncoded: false)],
                currentDirectory: fixture.disk.repo()
            )
        )
        #expect(removed.succeeded, "\(removed.stderrText)")
        await fixture.project.refreshGit()
        #expect(fixture.disk.app.preferences.preferences(for: root).copySessions == nil)
    }

    @Test("A copy added while no agent's command, or two agents' ones, ran stands above the tabs")
    func addedByNobodyKnown() async throws {
        let fixture = try await fixture()
        try command(.preToolUse, "git status", in: fixture.first, fixture)
        _ = try await addByHand("by-user", fixture)
        _ = try await addByHand("beside-by-user", in: "..", fixture)
        await fixture.project.refreshGit()
        #expect(names(under: nil, fixture) == ["by-user"])
        #expect(fixture.project.externalWorktrees.map(\.folderName) == ["beside-by-user"])

        let git = "git worktree add x"
        try command(.preToolUse, git, in: fixture.first, fixture)
        try command(.preToolUse, git, in: fixture.second, fixture)
        _ = try await addByHand("by-either", fixture)
        await fixture.project.refreshGit()
        #expect(Set(names(under: nil, fixture)).contains("by-either"))
        #expect(names(under: fixture.first, fixture).isEmpty)
        #expect(names(under: fixture.second, fixture).isEmpty)
    }

    @Test("A copy no tab asked for stays in the workspace's own row")
    func unknownOwner() async throws {
        let fixture = try await fixture()
        let copy = try await makeCopy(
            fixture,
            name: "feat-unknown",
            session: "9a9a9a9a-0000-4000-8000-000000000009",
            pane: nil
        )
        #expect(fixture.project.agentCopies.ownerTab(of: copy) == nil)
        #expect(names(under: nil, fixture) == ["feat-unknown"])
        #expect(names(under: fixture.first, fixture).isEmpty)
        #expect(names(under: fixture.second, fixture).isEmpty)
    }

    /// Adds the copy `name` to main's agents folder as the hook does up to `git worktree add`, with a commit of
    /// its own so nothing removes it, and lists the worktrees again.
    private func addBeforeMarker(_ name: String, _ fixture: Fixture) async throws -> URL {
        let main = fixture.project.main.path
        let given = fixture.project.worktrees.workspaceEnvironment(of: fixture.first)
        let folder = URL(filePath: try #require(given[WorkspaceEnvironment.agentWorktrees]))
        let path = folder.appending(path: name, directoryHint: .isDirectory)
        let add = ["worktree", "add", "--quiet", "-b", "drakkar/\(name)", path.path(percentEncoded: false), "HEAD"]
        try await fixture.disk.git(add, in: main)
        try fixture.disk.write("work.txt", "\(name)\n", in: path)
        _ = try await fixture.disk.commitAll("work of \(name)", in: path)
        await fixture.project.refreshGit()
        return path
    }

    /// The agents' copies, workspaces and other worktrees `project` lists at `path`.
    private func listed(_ path: URL, in project: ProjectStore) -> [WorkspaceModel] {
        let key = PathKey.normalized(path)
        let all = Array(project.agentWorktrees.values.joined()) + project.workspaces + project.externalWorktrees
        return all.filter { PathKey.normalized($0.path) == key }
    }

    @Test("Before the hook writes its marker the copy is listed nowhere; the marker puts it under its tab at once")
    func copyBeforeMarker() async throws {
        let fixture = try await fixture()
        fixture.project.agentCopies.markerWait = .seconds(600)
        let path = try await addBeforeMarker("feat-early", fixture)
        #expect(listed(path, in: fixture.project).isEmpty)
        await fixture.project.refreshGit()
        #expect(listed(path, in: fixture.project).isEmpty)

        let main = fixture.project.main.path
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: main.path(percentEncoded: false),
            name: "feat-early",
            branch: "drakkar/feat-early",
            base: try await fixture.disk.git("rev-parse", "HEAD", in: main),
            parent: main.path(percentEncoded: false),
            createdBy: .subagent,
            agentName: "feat-early",
            sessionID: Self.secondSession,
            paneID: try fixture.pane(of: fixture.second).agentID
        )
        let gitdir = URL(filePath: try await fixture.disk.git("rev-parse", "--absolute-git-dir", in: path))
        try marker.encoded().write(to: gitdir.appending(path: DrakkarWorktreeMarker.fileName))
        await fixture.project.refreshGit()
        let copy = try #require(listed(path, in: fixture.project).first)
        #expect(copy.ownerName == "Claude")
        #expect(fixture.project.agentCopies.ownerTab(of: copy) === fixture.second)
        #expect(names(under: fixture.second, fixture) == ["feat-early"])
        #expect(names(under: nil, fixture).isEmpty)
    }

    @Test("When the hook fails to write the marker, the copy shows in the workspace's own row once the wait is over")
    func copyWithoutMarker() async throws {
        let fixture = try await fixture()
        fixture.project.agentCopies.markerWait = .milliseconds(200)
        let path = try await addBeforeMarker("feat-orphan", fixture)
        // Nothing changes on disk after the wait: the listing it starts itself shows the copy.
        #expect(await eventually { names(under: nil, fixture) == ["feat-orphan"] })
        let copy = try #require(listed(path, in: fixture.project).first)
        #expect(copy.ownerName == "Claude")
        #expect(fixture.project.agentCopies.ownerTab(of: copy) == nil)
    }

    @Test("A copy without a marker that the project finds on opening shows at once in the workspace's own row")
    func copyWithoutMarkerOnOpening() async throws {
        let fixture = try await fixture()
        fixture.project.agentCopies.markerWait = .seconds(600)
        let path = try await addBeforeMarker("feat-earlier", fixture)
        #expect(listed(path, in: fixture.project).isEmpty)

        await fixture.disk.relaunch()
        let project = await fixture.disk.open(fixture.disk.repo())
        let copy = try #require(listed(path, in: project).first)
        #expect(project.agentCopies.ownerTab(of: copy) == nil)
        #expect(
            project.agentCopies.agentWorktrees(under: project.main.path, tab: nil).map(\.folderName) == ["feat-earlier"]
        )
    }

    @Test("Once its tab closes, the copy goes back to the workspace's row; with one tab there is no tab row")
    func closedTab() async throws {
        let fixture = try await fixture()
        let third = fixture.project.tabState.addTab(in: fixture.project.main.path, kind: .shell, start: nil)
        let thirdSession = "8b8b8b8b-0000-4000-8000-000000000008"
        try start(thirdSession, in: third, fixture)
        _ = try await makeCopy(fixture, name: "feat-closed", session: thirdSession, pane: try fixture.pane(of: third))
        #expect(names(under: third, fixture) == ["feat-closed"])

        fixture.project.tabState.close(third, answer: .stop)
        #expect(names(under: nil, fixture) == ["feat-closed"])

        // One tab left with a copy of its own: no tab rows, so the copy is in the main row too.
        _ = try await makeCopy(
            fixture,
            name: "feat-one",
            session: Self.firstSession,
            pane: try fixture.pane(of: fixture.first)
        )
        fixture.project.tabState.close(fixture.second, answer: .stop)
        #expect(!fixture.project.listsTabRows(at: fixture.project.main.path))
        #expect(Set(names(under: nil, fixture)) == ["feat-closed", "feat-one"])
        #expect(names(under: fixture.first, fixture).isEmpty)
    }

    @Test("Clean up of a tab's row counts and plans only that tab's copies")
    func cleanUpPerTab() async throws {
        let fixture = try await fixture()
        _ = try await makeCopy(
            fixture,
            name: "feat-a",
            session: Self.firstSession,
            pane: try fixture.pane(of: fixture.first)
        )
        _ = try await makeCopy(
            fixture,
            name: "feat-b",
            session: Self.secondSession,
            pane: try fixture.pane(of: fixture.second)
        )
        let main = fixture.project.main.path
        let plan = try #require(await fixture.project.agentCopies.planCleanup(under: main, tab: fixture.second.id))
        #expect(Set(plan.staying.map(\.name)) == ["feat-b"])
        #expect(plan.going.isEmpty)
        #expect(await fixture.project.agentCopies.planCleanup(under: main, tab: nil) == nil)
    }
}
