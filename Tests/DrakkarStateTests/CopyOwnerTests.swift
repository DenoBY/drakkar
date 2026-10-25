import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Which tab's row an agent's copy stands under: copies made by the real `worktree-create` script from
/// the claude of one of two tabs, matched by the pane its marker names, then by the session.
@Suite("Agent copies under their tab", .serialized)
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
        let first = project.addTab(in: project.main.path, kind: .shell, start: nil)
        let second = project.addTab(in: project.main.path, kind: .shell, start: nil)
        let scripts = try WorktreeHooks.write(
            in: AppSupportFolder(url: disk.base.appending(path: "support", directoryHint: .isDirectory))
        )
        let fixture = Fixture(disk: disk, project: project, first: first, second: second, scripts: scripts)
        try start(Self.firstSession, in: first, fixture)
        try start(Self.secondSession, in: second, fixture)
        return fixture
    }

    private func start(_ session: String, in tab: TabModel, _ fixture: Fixture) throws {
        let pane = try fixture.pane(of: tab)
        fixture.disk.app.handle(HookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
    }

    /// Runs the hook as Claude Code does for `session`, from the pane `pane` when it names one, commits
    /// in the copy so nothing removes it, and lists it.
    private func makeCopy(
        _ fixture: Fixture,
        name: String,
        session: String,
        pane: PaneModel?
    ) async throws -> WorkspaceModel {
        var environment = fixture.project.workspaceEnvironment(of: fixture.first)
        if let pane { environment[ClaudeEnvironment.agentID] = pane.agentID }
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": session, "cwd": fixture.disk.repo().path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": name,
        ])
        let result = try await fixture.disk.runner.run(
            ProcessRequest(
                executable: fixture.scripts.create.path(percentEncoded: false),
                environment: environment,
                input: input,
                timeout: .seconds(30)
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
        fixture.project.agentWorktrees(under: fixture.project.main.path, tab: tab?.id).map(\.folderName)
    }

    @Test("The pane in the marker puts the copy under its tab, even when the session names the other tab")
    func matchesPane() async throws {
        let fixture = try await fixture()
        let copy = try await makeCopy(
            fixture,
            name: "feat-pane",
            session: Self.firstSession,
            pane: try fixture.pane(of: fixture.second)
        )
        #expect(fixture.project.ownerTab(of: copy) === fixture.second)
        #expect(names(under: fixture.second, fixture) == ["feat-pane"])
        #expect(names(under: fixture.first, fixture).isEmpty)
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
        #expect(fixture.project.ownerTab(of: copy) === fixture.second)
    }

    @Test("A marker without a pane, as older ones, matches the tab by its session")
    func fallsBackToSession() async throws {
        let fixture = try await fixture()
        let copy = try await makeCopy(fixture, name: "feat-session", session: Self.firstSession, pane: nil)
        #expect(copy.requester.pane == nil)
        #expect(fixture.project.ownerTab(of: copy) === fixture.first)
        #expect(names(under: fixture.first, fixture) == ["feat-session"])
        #expect(names(under: nil, fixture).isEmpty)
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
        #expect(fixture.project.ownerTab(of: copy) == nil)
        #expect(names(under: nil, fixture) == ["feat-unknown"])
        #expect(names(under: fixture.first, fixture).isEmpty)
        #expect(names(under: fixture.second, fixture).isEmpty)
    }

    @Test("Before the hook writes its marker, or when it fails to, the copy is the workspace's own, not a workspace")
    func copyBeforeMarker() async throws {
        let fixture = try await fixture()
        let main = fixture.project.main.path
        // As the hook does it, up to `git worktree add`.
        let folder = try #require(fixture.project.agentWorktreesFolder(workspace: WorktreeLocation.mainAgentsName))
        let path = folder.appending(path: "feat-early", directoryHint: .isDirectory)
        try await fixture.disk.git(
            "worktree", "add", "--quiet", "-b", "drakkar/feat-early", path.path(percentEncoded: false), "HEAD",
            in: main
        )
        try fixture.disk.write("work.txt", "early\n", in: path)
        _ = try await fixture.disk.commitAll("work of feat-early", in: path)
        await fixture.project.refreshGit()

        let key = PathKey.normalized(path)
        #expect(!fixture.project.workspaces.contains { PathKey.normalized($0.path) == key })
        #expect(!fixture.project.externalWorktrees.contains { PathKey.normalized($0.path) == key })
        let copies = fixture.project.agentWorktrees.values.joined()
        let copy = try #require(copies.first { PathKey.normalized($0.path) == key })
        #expect(copy.ownerName == "Claude")
        #expect(fixture.project.ownerTab(of: copy) == nil)
        #expect(names(under: nil, fixture) == ["feat-early"])

        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: main.path(percentEncoded: false),
            name: "feat-early",
            branch: "drakkar/feat-early",
            base: try await fixture.disk.git("rev-parse", "HEAD", in: main),
            parent: main.path(percentEncoded: false),
            createdBy: .subagent,
            agentName: "feat-early",
            sessionID: Self.firstSession,
            paneID: try fixture.pane(of: fixture.second).agentID
        )
        let gitdir = URL(filePath: try await fixture.disk.git("rev-parse", "--absolute-git-dir", in: path))
        try marker.encoded().write(to: gitdir.appending(path: DrakkarWorktreeMarker.fileName))
        await fixture.project.refreshGit()
        #expect(fixture.project.ownerTab(of: copy) === fixture.second)
        #expect(names(under: fixture.second, fixture) == ["feat-early"])
        #expect(names(under: nil, fixture).isEmpty)
    }

    @Test("Once its tab closes, the copy goes back to the workspace's row; with one tab there is no tab row")
    func closedTab() async throws {
        let fixture = try await fixture()
        let third = fixture.project.addTab(in: fixture.project.main.path, kind: .shell, start: nil)
        let thirdSession = "8b8b8b8b-0000-4000-8000-000000000008"
        try start(thirdSession, in: third, fixture)
        _ = try await makeCopy(fixture, name: "feat-closed", session: thirdSession, pane: try fixture.pane(of: third))
        #expect(names(under: third, fixture) == ["feat-closed"])

        fixture.project.close(third, answer: .stop)
        #expect(names(under: nil, fixture) == ["feat-closed"])

        // One tab left with a copy of its own: no tab rows, so the copy is in the main row too.
        _ = try await makeCopy(
            fixture,
            name: "feat-one",
            session: Self.firstSession,
            pane: try fixture.pane(of: fixture.first)
        )
        fixture.project.close(fixture.second, answer: .stop)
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
        let plan = try #require(await fixture.project.planCleanup(under: main, tab: fixture.second.id))
        #expect(Set(plan.staying.map(\.name)) == ["feat-b"])
        #expect(plan.going.isEmpty)
        #expect(await fixture.project.planCleanup(under: main, tab: nil) == nil)
    }
}
