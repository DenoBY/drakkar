import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of `delete_workspace` to the agents of this Mac, with the notices Review shows: the refusals of
/// the workspace named, of what keeps it — a Review dialog, an agent at work, Review busy, a removal or merge, a setup,
/// a creation, unsent notes, a synced-file conflict — and a Delete that keeps the branch.
@Suite("Delete workspace answers", .serialized, .hangGuard)
@MainActor
struct DeleteWorkspacePinTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let workspace: WorkspaceModel
        let broker: AgentWorkspaceBroker
        /// The pane of the main checkout's agent.
        let mainAgent: String
        /// The pane of the workspace's agent.
        let ownAgent: String

        var repo: URL { disk.repo() }
        var name: String { project.toolName(of: workspace) }
        var review: ReviewStore { disk.center.store(for: project) }

        func delete(_ arguments: [String: JSONValue] = [:], by agent: String? = nil) async -> MCPToolResult {
            await broker.call(tool: DrakkarMCPTools.deleteWorkspace, arguments: arguments, agentID: agent ?? mainAgent)
        }

        func deleteByName() async -> MCPToolResult {
            await delete(["workspace": .string(name)])
        }
    }

    /// A synced agent file the main checkout keeps out of git.
    private static let skill = ".claude/skills/build/SKILL.md"

    /// A repository opened with one workspace; `agentFiles` keeps ``skill`` out of git, so the workspace syncs it.
    ///
    /// This Mac's host keeps the preferences, as the app's does: it knows the names the window gives.
    private func fixture(agentFiles: Bool = false) async throws -> Fixture {
        let disk = try await DiskWorkspaces(hostPreferences: true)
        let repo = disk.repo()
        if agentFiles {
            try disk.write(".gitignore", ".claude/\n", in: repo)
            try await disk.commitAll("ignore", in: repo)
            try disk.write(Self.skill, "one\ntwo\nthree\n", in: repo)
        }
        await disk.app.start(launchDirectory: nil)
        _ = await disk.app.hookListening.launcher?.value
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        let main = try #require(project.tabState.addTab(in: repo, kind: .shell, start: nil).orderedPanes.first)
        let own = try #require(project.tabs(for: workspace).first?.orderedPanes.first)
        return Fixture(
            disk: disk,
            project: project,
            workspace: workspace,
            broker: AgentWorkspaceBroker(app: disk.app),
            mainAgent: main.agentID,
            ownAgent: own.agentID
        )
    }

    /// Expects exactly `reason` refused to the agent, with Review's notice of it — `notice` under a title that names
    /// the workspace, `reason` when not given — and the workspace still there.
    private func refused(
        _ result: MCPToolResult,
        _ reason: String,
        _ fixture: Fixture,
        notice: String? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(result.isError, sourceLocation: sourceLocation)
        #expect(result.text == "Not deleted: \(reason)", sourceLocation: sourceLocation)
        #expect(
            fixture.review.notice == .failure(title: "\(fixture.name) not deleted", detail: notice ?? reason),
            sourceLocation: sourceLocation
        )
        #expect(fixture.disk.exists(fixture.workspace.path), sourceLocation: sourceLocation)
    }

    /// Expects exactly the error `text` with no notice of Review's.
    private func error(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(result.isError, sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    @Test("A name two workspaces share, one no workspace goes by, main and another's workspace: no notice")
    func targets() async throws {
        let fixture = try await fixture()
        let other = try await fixture.disk.newWorkspace(in: fixture.project)
        let otherName = fixture.project.toolName(of: other)
        error(
            await fixture.delete(["workspace": .string(otherName)], by: fixture.ownAgent),
            "Only the agent in the main checkout deletes other workspaces; from \(fixture.name) you may delete only "
                + "\(fixture.name) itself and its child workspaces."
        )
        error(
            await fixture.delete(),
            "`workspace` is required in the main checkout: a workspace's name as list_workspaces gives it."
        )
        error(
            await fixture.delete(["workspace": "ws-99"]),
            "No workspace ws-99 in repo; list_workspaces shows the workspaces by name."
        )
        error(
            await fixture.delete(["workspace": "main"]),
            "main is the project's main checkout: it cannot be deleted. Name a workspace."
        )
        fixture.project.tabState.rename(other, to: fixture.name)
        let paths = [fixture.workspace, other].map { WorkspaceEnvironment.path(of: $0.path) }
        let branches = [fixture.workspace, other].map { $0.branch ?? "none" }
        error(
            await fixture.deleteByName(),
            "\(fixture.name) names 2 workspaces of repo: \(fixture.name) on branch \(branches[0]) in \(paths[0]); "
                + "\(fixture.name) on branch \(branches[1]) in \(paths[1]). Drakkar's tools take a workspace only by "
                + "its name: ask the user to rename all but one in Drakkar's sidebar, then call again."
        )
        #expect(fixture.review.notice == nil)
        #expect(fixture.disk.exists(fixture.workspace.path) && fixture.disk.exists(other.path))
    }

    @Test("An agent's copy is no workspace: refused with a notice")
    func copyRefused() async throws {
        let fixture = try await fixture()
        let branch = try #require(fixture.workspace.branch)
        let copy = try await fixture.disk.addClaudeCopy("agent-a1", base: branch, in: fixture.workspace.path)
        await fixture.project.refreshGit()
        let model = try #require(
            fixture.project.copies.first { PathKey.normalized($0.path) == PathKey.normalized(copy) }
        )
        let agent = try #require(
            fixture.project.tabState.addTab(in: model.path, kind: .shell, start: nil).orderedPanes.first
        )
        let result = await fixture.delete(by: agent.agentID)
        let reason = "agent-a1 is not a workspace: only workspaces are deleted here."
        error(result, "Not deleted: \(reason)")
        #expect(fixture.review.notice == .failure(title: "agent-a1 not deleted", detail: reason))
        #expect(fixture.disk.exists(copy))
    }

    @Test("Review's Delete dialog open about it keeps it")
    func dialogOpen() async throws {
        let fixture = try await fixture()
        await fixture.review.finish.beginDelete(fixture.workspace)
        guard case .delete? = fixture.review.dialog else {
            Issue.record("expected the Delete dialog, got \(String(describing: fixture.review.dialog))")
            return
        }
        let result = await fixture.deleteByName()
        refused(
            result,
            "\(fixture.workspace.name) is open in Review's Delete dialog.",
            fixture,
            notice: "It is open in Review's Delete dialog."
        )
    }

    @Test("Another agent at work in its own workspace keeps it from its agent; the caller's own turn does not")
    func busyBesidesCaller() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        let second = try #require(
            fixture.project.tabState.addTab(in: fixture.workspace.path, kind: .shell, start: nil).orderedPanes.first
        )
        app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "own", agentID: fixture.ownAgent))
        app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "second", agentID: second.agentID))
        let result = await fixture.delete(by: fixture.ownAgent)
        refused(
            result,
            "\(fixture.workspace.name)'s agent is still working.",
            fixture,
            notice: "Its agent is still working."
        )
        #expect(fixture.review.finish.deferredInHost.isEmpty)
    }

    @Test("Review busy with another merge, push or delete, or the workspace being merged or removed, keeps it")
    func claimed() async throws {
        let fixture = try await fixture()
        fixture.review.isRunning = true
        refused(
            await fixture.deleteByName(),
            "Review is running another merge, push or delete. Try again when it is done.",
            fixture
        )
        fixture.review.isRunning = false
        let key = PathKey.normalized(fixture.workspace.path)
        fixture.project.removals.finishingByUser.insert(key)
        refused(
            await fixture.deleteByName(),
            "\(fixture.workspace.name) is being merged or removed right now. Try again when that is done.",
            fixture,
            notice: "It is being merged or removed right now. Try again when that is done."
        )
        fixture.project.removals.finishingByUser.remove(key)
        #expect(!fixture.review.isRunning)
    }

    @Test("A setup, a full setup or a creation running there keeps it")
    func running() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let key = PathKey.normalized(fixture.workspace.path)
        project.setups.runningFull[key] = "make full"
        refused(
            await fixture.deleteByName(),
            "\(fixture.workspace.name)'s setup or teardown is running. Try again once it ends.",
            fixture,
            notice: "Its setup or teardown is running. Try again once it ends."
        )
        project.setups.runningFull[key] = nil
        #expect(project.setups.markRunning(at: fixture.workspace.path))
        refused(
            await fixture.deleteByName(),
            "\(fixture.workspace.name)'s setup or teardown is running. Try again once it ends.",
            fixture,
            notice: "Its setup or teardown is running. Try again once it ends."
        )
        project.setups.running[key] = nil
        project.creations.pending.append(PendingWorkspace(name: fixture.workspace.folderName, agent: .claude))
        refused(
            await fixture.deleteByName(),
            "\(fixture.workspace.name) is still being created.",
            fixture,
            notice: "It is still being created."
        )
        project.creations.pending.removeAll()
    }

    @Test("Unsent review notes keep it")
    func unsentNotes() async throws {
        let fixture = try await fixture()
        let key = ReviewStore.key(fixture.workspace)
        fixture.review.notebook.notesByCopy[key] = [
            LineNote(note: ReviewNote(path: "shared.txt", line: 1, code: "one", text: "Why?"), onRemovedLine: false)
        ]
        refused(
            await fixture.deleteByName(),
            "\(fixture.workspace.name) has 1 unsent review note.",
            fixture,
            notice: "It has 1 unsent review note."
        )
    }

    @Test("Uncommitted files keep it")
    func uncommitted() async throws {
        let fixture = try await fixture()
        try fixture.disk.write("draft.txt", "draft\n", in: fixture.workspace.path)
        refused(
            await fixture.deleteByName(),
            "\(fixture.workspace.name) has uncommitted files: draft.txt.",
            fixture,
            notice: "It has uncommitted files: draft.txt."
        )
    }

    @Test("A merged workspace whose synced file conflicts with main's keeps it; the conflict shows on its row")
    func syncedConflict() async throws {
        let fixture = try await fixture(agentFiles: true)
        let (disk, workspace) = (fixture.disk, fixture.workspace)
        try disk.write("work.txt", "work\n", in: workspace.path)
        try await disk.commitAll("work", in: workspace.path)
        // Before the merge: the window checks the synced files by itself as soon as it sees one.
        try disk.write(Self.skill, "one\nmain's\nthree\n", in: fixture.repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\n", in: workspace.path)
        let branch = try #require(workspace.branch)
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "Merge work", branch, in: fixture.repo)
        await fixture.project.refreshGit()
        let result = await fixture.deleteByName()
        refused(
            result,
            WorkspaceHold.syncedFileConflict([Self.skill]).sentence(of: workspace.name),
            fixture,
            notice: WorkspaceHold.syncedFileConflict([Self.skill]).notice
        )
        #expect(workspace.agentFileConflicts.map(\.path) == [Self.skill])
    }

    @Test("With Settings keeping branches the answer names the branch that stays; the notice offers Undo")
    func keptBranch() async throws {
        let fixture = try await fixture()
        fixture.disk.app.appSettings.settings.deleteBranchWhenMerged = false
        let branch = try #require(fixture.workspace.branch)
        let result = await fixture.deleteByName()
        #expect(!result.isError, "\(result.text)")
        #expect(
            result.text
                == "Deleted \(fixture.name); the user can undo it in Drakkar for 2 minutes. Its branch \(branch) "
                + "stays, as Drakkar's settings say."
        )
        #expect(!fixture.disk.exists(fixture.workspace.path))
        guard case .deleted(let title, let detail, .byAgent, _, let undo?)? = fixture.review.notice else {
            Issue.record("expected the deleted notice with Undo, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "\(fixture.workspace.name) deleted")
        #expect(detail.isEmpty)
        #expect(fixture.disk.app.workspaceTrash.trash.holds(undo.batch))
    }

    @Test("Its own workspace kept for the turn's end names the branch that stays")
    func ownKeptBranch() async throws {
        let fixture = try await fixture()
        fixture.disk.app.appSettings.settings.deleteBranchWhenMerged = false
        let branch = try #require(fixture.workspace.branch)
        fixture.disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: fixture.ownAgent))
        let result = await fixture.delete(by: fixture.ownAgent)
        #expect(!result.isError, "\(result.text)")
        #expect(
            result.text
                == "\(fixture.name) is deleted when this turn ends. Its branch \(branch) stays, as Drakkar's settings say."
        )
        #expect(fixture.review.finish.deferredInHost[fixture.ownAgent] != nil)
        #expect(fixture.review.notice == nil)
    }
}
