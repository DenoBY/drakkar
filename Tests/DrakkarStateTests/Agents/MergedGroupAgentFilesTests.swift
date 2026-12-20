import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// An agent's workspace of several repositories whose project keeps a skill out of git, its copy there without a
/// record: once merged it goes by itself only while that skill matches its target's, and its agent's Delete goes as it
/// always did.
@Suite("Synced files without a record of merged workspaces of several repositories", .serialized, .hangGuard)
@MainActor
struct MergedGroupAgentFilesTests {
    private static let skill = ".claude/skills/build/SKILL.md"
    private static let agreed = "one\ntwo\n"

    private struct Fixture {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let model: WorkspaceModel
        let group: WorkspaceGroup
        /// The worktree of `api` in the workspace.
        let api: URL
        /// The pane of the main checkout's agent, which made the workspace.
        let maker: String
    }

    /// The workspace `form` of `api` and `web`, which the main checkout's agent of the folder `ivroshe` made.
    ///
    /// `api` keeps `.claude/` out of git with a skill on disk; the record of its copy in the workspace is dropped, as a
    /// copy that failed leaves it.
    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web"],
            hostPreferences: true,
            hostRunLog: true
        )
        let api = disk.repo("ivroshe/api")
        try disk.write(".gitignore", ".claude/\n", in: api)
        try await disk.commitAll("ignore", in: api)
        try disk.write(Self.skill, Self.agreed, in: api)
        await disk.app.start(launchDirectory: nil)
        let root = await disk.open(disk.repo("ivroshe"))
        let pane = try #require(root.tabState.addTab(in: root.main.path, kind: .shell, start: nil).orderedPanes.first)
        let task: JSONValue = ["task": "Do form", "name": "form", "type": "feature", "projects": ["api", "web"]]
        let result = await AgentWorkspaceBroker(app: disk.app)
            .call(tool: DrakkarMCPTools.createWorkspaces, arguments: ["tasks": [task]], agentID: pane.agentID)
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { root.creations.pending.isEmpty })
        for member in root.members { await member.refreshGit() }
        let model = try #require(root.workspaces.first { root.toolName(of: $0) == "form" })
        #expect(await eventually { !root.tabs(for: model).isEmpty })
        let group = try #require(root.groups.workspaceGroup(of: model))
        let worktree = try #require(group.member(of: api)).worktree
        #expect(read(Self.skill, in: worktree) == Self.agreed)
        let sync = AgentFilesSync(git: disk.client)
        #expect(await sync.record(of: worktree) != nil)
        let gitdir = try await disk.git("rev-parse", "--absolute-git-dir", in: worktree)
        try FileManager.default.removeItem(
            at: URL(filePath: gitdir.trimmingCharacters(in: .whitespacesAndNewlines))
                .appending(path: AgentFilesRecord.folderName)
        )
        #expect(await sync.record(of: worktree) == nil)
        return Fixture(disk: disk, root: root, model: model, group: group, api: worktree, maker: pane.agentID)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    /// Commits in the workspace's `api` while its agent works, merges it into the main branch with git, and stops it.
    ///
    /// Returns once Drakkar checked the workspace.
    private func mergeAndStop(_ fixture: Fixture) async throws {
        let (disk, root) = (fixture.disk, fixture.root)
        let agent = try #require(root.tabs(for: fixture.model).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: agent.hookSession, agentID: agent.agentID))
        try disk.write("a.txt", "a\n", in: fixture.api)
        try await disk.commitAll("Add a", in: fixture.api)
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge", "feature/form", in: disk.repo("ivroshe/api"))
        for store in root.members { await store.refreshGit() }
        disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: agent.hookSession, agentID: agent.agentID))
        await settle(root)
    }

    private func settle(_ root: ProjectStore) async {
        for store in root.members { await store.refreshGit() }
        await root.removals.mergeCheckTask?.value
    }

    @Test("A merged workspace whose project's skill without a record differs from its target's stays, its edit kept")
    func unrecordedEditKeepsGroup() async throws {
        let fixture = try await fixture()
        let (disk, root) = (fixture.disk, fixture.root)
        try disk.write(Self.skill, Self.agreed + "from the workspace\n", in: fixture.api)
        try await mergeAndStop(fixture)
        #expect(
            await eventually { disk.app.appWindows.allStores.contains { $0.copies.contains { $0.mergedTip != nil } } }
        )
        await settle(root)
        #expect(disk.exists(fixture.group.folder), "\(String(describing: root.notice))")
        #expect(read(Self.skill, in: fixture.api) == Self.agreed + "from the workspace\n")
        #expect(disk.app.workspaceGroups.all.map(\.id) == [fixture.group.id])

        // The same skill as its target's: nothing of it is lost.
        try disk.write(Self.skill, Self.agreed, in: fixture.api)
        await settle(root)
        #expect(await eventually { !disk.exists(fixture.group.folder) })
    }

    @Test("A merged workspace whose project's synced files without a record match its target's is removed")
    func unrecordedSameGoes() async throws {
        let fixture = try await fixture()
        try await mergeAndStop(fixture)
        #expect(await eventually { !fixture.disk.exists(fixture.group.folder) })
        #expect(!fixture.disk.exists(fixture.api))
        // The record goes once the window took the host's word, after the folders.
        #expect(await eventually { fixture.disk.app.workspaceGroups.all.isEmpty })
    }

    @Test("The agent's Delete of a workspace whose project's skill without a record differs deletes it, as before")
    func agentDeleteUnchanged() async throws {
        let fixture = try await fixture()
        let (disk, root) = (fixture.disk, fixture.root)
        try disk.write(Self.skill, Self.agreed + "from the workspace\n", in: fixture.api)
        let agent = try #require(root.tabs(for: fixture.model).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: agent.hookSession, agentID: agent.agentID))

        let deleted = await AgentWorkspaceBroker(app: disk.app)
            .call(tool: DrakkarMCPTools.deleteWorkspace, arguments: ["workspace": "form"], agentID: fixture.maker)

        #expect(!deleted.isError, "\(deleted.text)")
        #expect(!disk.exists(fixture.group.folder))
        #expect(!disk.exists(fixture.api))
        #expect(disk.app.workspaceGroups.all.isEmpty)
    }
}
