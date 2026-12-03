import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The project's copy list in subagents' copies on real repositories: the real `worktree-create` hook
/// asks the app's hook server at `/copy`, and the app copies from the workspace the copy was made from.
@Suite("Agent copy files", .serialized, .hangGuard)
@MainActor
struct AgentCopyFilesTests {
    /// A workspace with a shell tab, its project and the hook server the app listens on.
    private struct Fixture {
        let disk: DiskWorkspaces
        let server: LocalHookServer
        let endpoint: HookEndpoint
        let project: ProjectStore
        let workspace: WorkspaceModel
        let tab: TabModel
        /// Where the project's setup writes the folder it runs in.
        let setupRuns: URL
    }

    /// Opens a repository whose `.worktreeinclude` names `vendor/` and `.claude/settings.local.json`,
    /// both ignored by git, with a setup that leaves a trace, and makes a workspace of it.
    private func fixture(syncing notes: Bool = false) async throws -> Fixture {
        let relay = EngineHookRelay()
        let server = LocalHookServer(receiver: relay, token: "t0k")
        // No claude runs the copy's session, so the app would take the copy for one whose agent is gone and remove
        // it as soon as it sees it: only the test refreshes the app.
        let disk = try await DiskWorkspaces(hookServer: server, hooks: relay, hostWatchesFolders: false)
        await disk.app.start(launchDirectory: nil)
        let endpoint = try await server.start()
        let repo = disk.repo()
        try disk.write(".gitignore", "vendor/\n.claude/settings.local.json\nnotes\n", in: repo)
        if !notes {
            try disk.write(".worktreeinclude", "vendor/\n.claude/settings.local.json\n", in: repo)
        }
        try await disk.commitAll("ignores", in: repo)
        try disk.write("vendor/lib/a.php", "lib\n", in: repo)
        try disk.write(".claude/settings.local.json", "{\"local\": true}\n", in: repo)
        try disk.write("notes/todo.md", "todo\n", in: repo)
        let setupRuns = disk.base.appending(path: "setup-runs.txt")
        let project = await disk.open(repo)
        project.updatePreferences { entry in
            entry.setupCommand = "pwd -P >> '\(setupRuns.path(percentEncoded: false))'"
            if notes {
                entry.copyPaths = ["vendor/"]
                entry.syncPaths = ["notes"]
            }
        }
        // The host reads the lists for an agent's copy from its own preferences, which the change reaches later.
        await disk.app.services.preferences?.flush()
        let workspace = try await disk.newWorkspace(in: project)
        let tab = project.addTab(in: workspace.path, kind: .shell, start: nil)
        return Fixture(
            disk: disk,
            server: server,
            endpoint: endpoint,
            project: project,
            workspace: workspace,
            tab: tab,
            setupRuns: setupRuns
        )
    }

    /// Runs the real `worktree-create` hook as the claude of pane `agentID` in the fixture's tab does.
    private func runCreateHook(_ fixture: Fixture, agentID: String, name: String) async throws -> URL {
        let scripts = try WorktreeHooks.write(
            in: fixture.disk.base.appending(path: "support", directoryHint: .isDirectory)
        )
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": "3a651bcb-7015-4a40-884c-756d61ef59d2",
            "cwd": fixture.workspace.path.path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": name,
        ])
        var environment = fixture.project.workspaceEnvironment(of: fixture.tab)
        environment[DrakkarEnvironment.hookURL] = fixture.endpoint.url.absoluteString
        environment[DrakkarEnvironment.token] = fixture.endpoint.token
        environment[DrakkarEnvironment.agentID] = agentID
        let result = try await fixture.disk.runner.run(
            ProcessRequest(
                executable: scripts.create.path(percentEncoded: false),
                environment: environment,
                input: input
            )
        )
        #expect(result.succeeded, "\(result.stderrText)")
        let path = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(filePath: DiskWorkspaces.realPath(URL(filePath: path)), directoryHint: .isDirectory)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    @Test("A subagent's copy gets vendor/ and .claude/settings.local.json of .worktreeinclude, without setup or ports")
    func copyListInSubagentCopy() async throws {
        let fixture = try await fixture()
        #expect(read("vendor/lib/a.php", in: fixture.workspace.path) == "lib\n")
        let ranIn = { (self.read("setup-runs.txt", in: fixture.disk.base) ?? "").split(separator: "\n") }
        #expect(await eventually { ranIn().count == 1 })
        let agentID = try #require(fixture.tab.orderedPanes.first).agentID

        let copy = try await runCreateHook(fixture, agentID: agentID, name: "agent-a1234567")
        #expect(read("vendor/lib/a.php", in: copy) == "lib\n")
        #expect(read(".claude/settings.local.json", in: copy) == "{\"local\": true}\n")
        #expect(ranIn() == [Substring(DiskWorkspaces.realPath(fixture.workspace.path))])
        let marker = try await WorktreeMarkerStore(git: fixture.disk.client).read(in: copy)
        #expect(marker?.createdBy == .subagent)
        #expect(marker?.ports == nil)
        #expect(try await fixture.disk.git("status", "--porcelain", in: copy).isEmpty)
        await fixture.server.stop()
    }

    @Test("A synced line reaches a workspace as its own copy and its subagent's copy as a link to the workspace's")
    func syncedLine() async throws {
        let fixture = try await fixture(syncing: true)
        let notes = fixture.workspace.path.appending(path: "notes")
        #expect(read("notes/todo.md", in: fixture.workspace.path) == "todo\n")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: notes.path(percentEncoded: false))) == nil)
        let record = await AgentFilesSync(git: fixture.disk.client).record(of: fixture.workspace.path)
        #expect(record?.roots == ["notes"])
        let agentID = try #require(fixture.tab.orderedPanes.first).agentID

        let copy = try await runCreateHook(fixture, agentID: agentID, name: "agent-c1234567")
        let link = try FileManager.default.destinationOfSymbolicLink(
            atPath: copy.appending(path: "notes").path(percentEncoded: false)
        )
        #expect(DiskWorkspaces.realPath(URL(filePath: link)) == DiskWorkspaces.realPath(notes))
        #expect(read("vendor/lib/a.php", in: copy) == "lib\n")
        #expect(try await fixture.disk.git("status", "--porcelain", in: copy).isEmpty)
        await fixture.server.stop()
    }

    @Test("A copy asked for by a pane Drakkar does not know gets the copy list too: its marker names its workspace")
    func unknownPane() async throws {
        let fixture = try await fixture()
        let copy = try await runCreateHook(fixture, agentID: "not-a-pane", name: "agent-b7654321")
        #expect(fixture.disk.exists(copy.appending(path: "shared.txt")))
        #expect(read("vendor/lib/a.php", in: copy) == "lib\n")
        await fixture.server.stop()
    }
}
