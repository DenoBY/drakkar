import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of `merge_workspace` to the agents of this Mac, with the notices Review shows: the refusals of the
/// workspace named, of its title and of what keeps it — a Review dialog, an agent at work, Review busy, a merge or
/// removal — then a conflict, synced files carried or left open, the Delete after the merge kept or lost, the stash, the
/// workspace that goes by itself and a workspace of several repositories.
@Suite("Merge workspace answers", .serialized, .hangGuard)
@MainActor
struct MergeWorkspacePinTests {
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

        func merge(_ arguments: [String: JSONValue] = [:], by agent: String? = nil) async -> MCPToolResult {
            await broker.call(tool: DrakkarMCPTools.mergeWorkspace, arguments: arguments, agentID: agent ?? mainAgent)
        }

        func mergeByName(_ arguments: [String: JSONValue] = [:]) async -> MCPToolResult {
            await merge(arguments.merging(["workspace": .string(name)]) { _, named in named })
        }
    }

    /// A synced agent file the main checkout keeps out of git.
    private static let skill = ".claude/skills/build/SKILL.md"

    /// A repository opened with one workspace; `commit` gives it a commit of its own; `agentFiles` keeps ``skill`` out
    /// of git, so the workspace syncs it; `cut` stands between the app and this Mac's host.
    ///
    /// This Mac's host keeps the preferences, as the app's does: it knows the names the window gives.
    private func fixture(commit: Bool = true, agentFiles: Bool = false, cut: CallCut? = nil) async throws -> Fixture {
        var transport: (@Sendable (any HostTransport) -> any HostTransport)?
        if let cut { transport = { cut.wrap($0) } }
        let disk = try await DiskWorkspaces(transport: transport, hostPreferences: true)
        let repo = disk.repo()
        if agentFiles {
            try disk.write(".gitignore", ".claude/\n", in: repo)
            try await disk.commitAll("ignore", in: repo)
            try disk.write(Self.skill, "one\ntwo\nthree\nfour\n", in: repo)
        }
        await disk.app.start(launchDirectory: nil)
        _ = await disk.app.hookListening.launcher?.value
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        if commit {
            try disk.write("work.txt", "work\n", in: workspace.path)
            try await disk.commitAll("work", in: workspace.path)
            await refresh(project)
        }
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

    private func refresh(_ project: ProjectStore) async {
        await project.refreshGit()
        await project.agentCopies.agentFileCheckTask?.value
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    /// Expects exactly `reason` refused to the agent, with Review's notice of it — `notice` under a title that names
    /// the workspace, `reason` when not given — and nothing merged.
    private func refused(
        _ result: MCPToolResult,
        _ reason: String,
        _ fixture: Fixture,
        notice: String? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(result.isError, sourceLocation: sourceLocation)
        #expect(result.text == "Not merged: \(reason)", sourceLocation: sourceLocation)
        #expect(
            fixture.review.notice == .failure(title: "\(fixture.name) not merged", detail: notice ?? reason),
            sourceLocation: sourceLocation
        )
        #expect(read("work.txt", in: fixture.repo) == nil, sourceLocation: sourceLocation)
    }

    /// Expects exactly the error `text` with no notice of Review's.
    private func error(
        _ result: MCPToolResult,
        _ text: String,
        _ fixture: Fixture,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(result.isError, sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
        #expect(fixture.review.notice == nil, sourceLocation: sourceLocation)
    }

    // MARK: - Refused

    @Test("A title that is no string, of several lines or too long merges nothing; no notice")
    func titles() async throws {
        let fixture = try await fixture()
        error(await fixture.mergeByName(["title": 3]), "`title` must be a string. Nothing was merged.", fixture)
        error(await fixture.mergeByName(["title": "a\nb"]), "`title` must be one line. Nothing was merged.", fixture)
        error(
            await fixture.mergeByName(["title": .string(String(repeating: "a", count: 101))]),
            "`title` has 101 characters, more than 100. Nothing was merged.",
            fixture
        )
        #expect(read("work.txt", in: fixture.repo) == nil)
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
        let result = await fixture.merge(by: agent.agentID)
        let reason = "agent-a1 is not a workspace: only workspaces merge."
        #expect(result.isError)
        #expect(result.text == "Not merged: \(reason)")
        #expect(fixture.review.notice == .failure(title: "agent-a1 not merged", detail: reason))
    }

    @Test("Review's Merge dialog open about it keeps it")
    func dialogOpen() async throws {
        let fixture = try await fixture()
        await fixture.review.finish.beginMerge(fixture.workspace)
        guard case .merge? = fixture.review.dialog else {
            Issue.record("expected the Merge dialog, got \(String(describing: fixture.review.dialog))")
            return
        }
        refused(
            await fixture.mergeByName(),
            "\(fixture.workspace.name) is open in Review's Merge dialog.",
            fixture,
            notice: "It is open in Review's Merge dialog."
        )
    }

    @Test("Another agent at work in it keeps it")
    func busyAgent() async throws {
        let fixture = try await fixture()
        fixture.disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: fixture.ownAgent))
        refused(
            await fixture.mergeByName(),
            "\(fixture.workspace.name)'s agent is still working.",
            fixture,
            notice: "Its agent is still working."
        )
    }

    @Test("Review busy with another merge, push or delete, or the workspace being merged or removed, keeps it")
    func claimed() async throws {
        let fixture = try await fixture()
        fixture.review.isRunning = true
        refused(
            await fixture.mergeByName(),
            "Review is running another merge, push or delete. Try again when it is done.",
            fixture
        )
        fixture.review.isRunning = false
        let key = PathKey.normalized(fixture.workspace.path)
        fixture.project.removals.finishingByUser.insert(key)
        refused(
            await fixture.mergeByName(),
            "\(fixture.workspace.name) is being merged or removed right now. Try again when that is done.",
            fixture,
            notice: "It is being merged or removed right now. Try again when that is done."
        )
        fixture.project.removals.finishingByUser.remove(key)
        #expect(!fixture.review.isRunning)
    }

    // MARK: - Conflicts

    @Test("A code conflict: the answer says how to resolve it, the notice names the files")
    func codeConflict() async throws {
        let fixture = try await fixture(commit: false)
        let disk = fixture.disk
        try disk.write("shared.txt", "main's\n", in: fixture.repo)
        try await disk.commitAll("main's", in: fixture.repo)
        try disk.write("shared.txt", "workspace's\n", in: fixture.workspace.path)
        try await disk.commitAll("workspace's", in: fixture.workspace.path)
        await refresh(fixture.project)
        let result = await fixture.mergeByName(["delete": true])
        let folder = WorkspaceEnvironment.path(of: fixture.workspace.path)
        #expect(result.isError)
        #expect(
            result.text
                == "Not merged: \(fixture.name) can't merge cleanly into main. Nothing changed.\n"
                + "Conflicts: shared.txt (1 conflict).\n"
                + "To resolve: in \(folder), merge main into the workspace's branch, resolve the conflicts keeping the "
                + "intent of both sides, run the tests, commit, then call merge_workspace again."
        )
        #expect(
            fixture.review.notice
                == .failure(
                    title: "Not merged: \(fixture.workspace.name) can’t merge cleanly into main",
                    detail: "Conflicts: shared.txt (1 conflict)."
                )
        )
    }

    @Test("Uncommitted changes of main in the way: the answer asks the user to put them aside")
    func uncommittedInTarget() async throws {
        let fixture = try await fixture(commit: false)
        let disk = fixture.disk
        try disk.write("shared.txt", "workspace's\n", in: fixture.workspace.path)
        try await disk.commitAll("workspace's", in: fixture.workspace.path)
        try disk.write("shared.txt", "uncommitted\n", in: fixture.repo)
        await refresh(fixture.project)
        let result = await fixture.mergeByName()
        #expect(result.isError)
        #expect(
            result.text
                == "Not merged: \(fixture.name) can't merge cleanly into main. Nothing changed.\n"
                + "Conflicts: shared.txt.\n"
                + "Only uncommitted changes in main are in the way. Ask the user to commit or put them aside, then "
                + "call merge_workspace again."
        )
        #expect(
            fixture.review.notice
                == .failure(
                    title: "Not merged: \(fixture.workspace.name) can’t merge cleanly into main",
                    detail: "Conflicts: shared.txt."
                )
        )
    }

    @Test("A synced-file conflict marks the file; settled, the next call merges and carries it")
    func syncedConflict() async throws {
        let fixture = try await fixture(commit: false, agentFiles: true)
        let disk = fixture.disk
        let path = fixture.workspace.path
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: fixture.repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: path)
        try disk.write("work.txt", "work\n", in: path)
        try await disk.commitAll("work", in: path)
        await refresh(fixture.project)
        let marked = WorkspaceEnvironment.path(of: path.appending(path: Self.skill))
        let first = await fixture.mergeByName()
        #expect(first.isError)
        #expect(
            first.text
                == "Not merged: \(fixture.name) can't merge cleanly into main. Nothing was merged.\n"
                + "Conflicts: \(Self.skill) (synced file).\n"
                + AgentFileWording.settleMarkers(
                    target: "main",
                    paths: [marked],
                    then: "call merge_workspace again to merge."
                )
        )
        #expect(
            fixture.review.notice
                == .failure(
                    title: "Not merged: \(fixture.workspace.name) can’t merge cleanly into main",
                    detail: "Conflicts: \(Self.skill) (synced file)."
                )
        )
        let unsettled = await fixture.mergeByName()
        let reason = "Conflict markers are still in \(Self.skill). Settle them, then merge again."
        #expect(unsettled.text == "Not merged: \(reason)")
        #expect(fixture.review.notice == .failure(title: "\(fixture.name) not merged", detail: reason))

        try disk.write(Self.skill, "one\nboth\nthree\nfour\n", in: path)
        let settled = await fixture.mergeByName()
        #expect(!settled.isError, "\(settled.text)")
        #expect(
            settled.text
                == "Merged \(fixture.name) into main: 1 commit, 1 file.\nCarried 1 synced file into main."
        )
    }

    @Test("Merged already with a synced file not carried: marked; once settled only carried, then deleted")
    func alreadyMergedCarry() async throws {
        let fixture = try await fixture(commit: false, agentFiles: true)
        let disk = fixture.disk
        let path = fixture.workspace.path
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: fixture.repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: path)
        try disk.write("work.txt", "work\n", in: path)
        try await disk.commitAll("work", in: path)
        await refresh(fixture.project)
        try await disk.git("merge", "--quiet", "--no-edit", try #require(fixture.workspace.branch), in: fixture.repo)
        await refresh(fixture.project)
        let marked = WorkspaceEnvironment.path(of: path.appending(path: Self.skill))

        let first = await fixture.mergeByName(["delete": true])
        #expect(!first.isError, "\(first.text)")
        #expect(
            first.text
                == "\(fixture.name) is already merged into main.\n"
                + "Synced files not carried into main: SKILL.md not carried: main changed the same lines.\n"
                + AgentFileWording.settleMarkers(
                    target: "main",
                    paths: [marked],
                    then: "call merge_workspace again to carry them."
                )
        )
        #expect(disk.exists(path))

        try disk.write(Self.skill, "one\nboth\nthree\nfour\n", in: path)
        let second = await fixture.mergeByName(["delete": true])
        #expect(!second.isError, "\(second.text)")
        #expect(
            second.text
                == "\(fixture.name) is already merged into main.\nCarried 1 synced file into main.\n"
                + "Deleted \(fixture.name) with its branch."
        )
        #expect(!disk.exists(path))
        guard case .deleted(let title, _, _, _, _)? = fixture.review.notice else {
            Issue.record("expected the deleted notice, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "\(fixture.workspace.name) deleted")
    }

    // MARK: - After the merge

    @Test("Delete after the merge kept for unsent notes: the answer and the notice say why")
    func keptAfterMerge() async throws {
        let fixture = try await fixture()
        let review = fixture.review
        review.pick(fixture.workspace)
        _ = await eventually { review.target === fixture.workspace && !review.isLoading }
        review.notebook.addNote(path: "work.txt", line: 1, onRemovedLine: false, code: "work", text: "Rename it")
        let result = await fixture.mergeByName(["delete": true])
        #expect(!result.isError, "\(result.text)")
        #expect(
            result.text
                == "Merged \(fixture.name) into main: 1 commit, 1 file.\n"
                + "\(fixture.name) was kept, not deleted: \(fixture.name) has 1 unsent review note."
        )
        #expect(
            review.notice
                == .failure(
                    title: "Merged; \(fixture.workspace.name) kept",
                    detail: "It has 1 unsent review note."
                )
        )
    }

    @Test("Delete after the merge whose answer the host never gave: unknown, the notice says it may be deleted")
    func deleteAnswerLost() async throws {
        let cut = CallCut()
        let fixture = try await fixture(cut: cut)
        let path = fixture.workspace.path
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "ws", agentID: fixture.ownAgent))
        // The connection drops once the window agreed to retire the tabs, before the host's answer comes.
        cut.arm(after: "workspace.deleteAfterTurn.retired")
        let call = Task { await fixture.mergeByName(["delete": true]) }
        #expect(await eventually { cut.didCut })
        await fixture.disk.app.machines.thisMac.client.abandonPending()
        let result = await call.value
        #expect(result.isError)
        #expect(
            result.text
                == "Whether \(fixture.name) was merged is unknown: Drakkar's host did not say. Check it with "
                + "list_workspaces."
        )
        #expect(
            fixture.review.notice
                == .failure(title: "\(fixture.name) may be deleted", detail: HostError.outcomeUnknown.sentence)
        )
        cut.heal()
        #expect(await eventually { !fixture.disk.exists(path) })
        #expect(await eventually { fixture.review.finish.unknownInHost.isEmpty })
    }

    @Test("Main's uncommitted changes that could not come back stay in a stash the answer names")
    func stash() async throws {
        let fixture = try await fixture(commit: false)
        let disk = fixture.disk
        try disk.write("shared.txt", "line\n", in: fixture.repo)
        try await disk.commitAll("shared", in: fixture.repo)
        await refresh(fixture.project)
        try await disk.git("merge", "--quiet", "--ff-only", "main", in: fixture.workspace.path)
        try disk.write("shared.txt", "line\nfeature\n", in: fixture.workspace.path)
        try await disk.commitAll("feature", in: fixture.workspace.path)
        try disk.write("shared.txt", "top\nline\n", in: fixture.repo)
        // A hook that writes where the stash comes back: it cannot.
        let hook = fixture.repo.appending(path: ".git/hooks/post-merge")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho hooked > shared.txt\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
        await refresh(fixture.project)
        let result = await fixture.mergeByName()
        #expect(!result.isError, "\(result.text)")
        let stash = try await disk.git("rev-parse", "--short=7", "refs/stash", in: fixture.repo)
        #expect(
            result.text
                == "Merged \(fixture.name) into main: 1 commit, 1 file.\n"
                + "main's own uncommitted changes could not come back and stay in stash \(stash)."
        )
    }

    @Test("Merged without delete, an agent's child workspace goes by itself")
    func deletesByItself() async throws {
        let fixture = try await fixture()
        let made = await fixture.broker.call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": "Do the form", "name": "form", "type": "feature"]]],
            agentID: fixture.ownAgent
        )
        #expect(!made.isError, "\(made.text)")
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
        let child = try #require(fixture.project.children(of: fixture.workspace).first)
        try fixture.disk.write("form.txt", "form\n", in: child.path)
        try await fixture.disk.commitAll("form", in: child.path)
        await refresh(fixture.project)
        let childAgent = try #require(fixture.project.tabs(for: child).first?.agentPane)
        #expect(await eventually { childAgent.command != nil })
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .stop, sessionID: childAgent.hookSession, agentID: childAgent.agentID)
        )
        let result = await fixture.merge(
            ["workspace": .string(fixture.project.toolName(of: child))],
            by: fixture.ownAgent
        )
        let branch = try #require(fixture.workspace.branch)
        #expect(!result.isError, "\(result.text)")
        #expect(
            result.text
                == "Merged form into \(branch): 1 commit, 1 file. Drakkar deletes it on its own once its agents stop "
                + "working; Undo for 2 minutes."
        )
    }

    // MARK: - Several repositories

    private struct GroupFixture {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let broker: AgentWorkspaceBroker
        /// The pane of the main checkout's agent.
        let agent: String
        let model: WorkspaceModel
        let group: WorkspaceGroup

        var review: ReviewStore { disk.center.store(for: root) }

        func merge(_ arguments: [String: JSONValue] = ["workspace": "form"]) async -> MCPToolResult {
            await broker.call(tool: DrakkarMCPTools.mergeWorkspace, arguments: arguments, agentID: agent)
        }

        /// Commits `file` with `text` in the worktree of `project`, and lets every store read it.
        func commit(_ file: String, _ text: String = "x\n", in project: String) async throws {
            let member = try #require(group.member(of: disk.repo("ivroshe/\(project)")))
            try disk.write(file, text, in: member.worktree)
            try await disk.commitAll("Add \(file)", in: member.worktree)
            for store in root.members { await store.refreshGit() }
        }
    }

    /// `ivroshe` without git holding `api` and `web`, with workspace `form` of both made by its main checkout's agent,
    /// whose agent stopped.
    private func groupFixture() async throws -> GroupFixture {
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web"],
            hostPreferences: true,
            hostRunLog: true
        )
        await disk.app.start(launchDirectory: nil)
        let root = await disk.open(disk.repo("ivroshe"))
        let pane = try #require(root.tabState.addTab(in: root.main.path, kind: .shell, start: nil).orderedPanes.first)
        let broker = AgentWorkspaceBroker(app: disk.app)
        let task: JSONValue = ["task": "Do form", "name": "form", "type": "feature", "projects": ["api", "web"]]
        let made = await broker.call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [task]],
            agentID: pane.agentID
        )
        #expect(!made.isError, "\(made.text)")
        #expect(await eventually { root.creations.pending.isEmpty })
        for member in root.members { await member.refreshGit() }
        let model = try #require(root.workspaces.first { root.toolName(of: $0) == "form" })
        #expect(await eventually { !root.tabs(for: model).isEmpty })
        let group = try #require(root.groups.workspaceGroup(of: model))
        let agent = try #require(root.tabs(for: model).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: agent.hookSession, agentID: agent.agentID))
        return GroupFixture(disk: disk, root: root, broker: broker, agent: pane.agentID, model: model, group: group)
    }

    @Test("A workspace of several merged with delete: every project, then deleted")
    func groupMergedAndDeleted() async throws {
        let fixture = try await groupFixture()
        try await fixture.commit("a.txt", in: "api")
        let result = await fixture.merge(["workspace": "form", "delete": true])
        #expect(!result.isError, "\(result.text)")
        #expect(
            result.text
                == "Merged form, every project:\n- api → main · 1 commit\nNo commits, left out: web.\n"
                + "Deleted form with its branches."
        )
        #expect(!fixture.disk.exists(fixture.group.folder))
    }

    @Test("A workspace of several with a conflict in one project: nothing merged, every project as it was")
    func groupConflict() async throws {
        let fixture = try await groupFixture()
        let web = fixture.disk.repo("ivroshe/web")
        try fixture.disk.write("b.txt", "main's\n", in: web)
        try await fixture.disk.commitAll("main's b", in: web)
        try await fixture.commit("a.txt", in: "api")
        try await fixture.commit("b.txt", "form's\n", in: "web")
        let result = await fixture.merge()
        #expect(result.isError)
        #expect(
            result.text
                == "Not merged: a project of form can't merge cleanly; every project is as it was:\n"
                + "- api: not merged\n- web: conflict in b.txt"
        )
        #expect(!fixture.disk.exists(fixture.disk.repo("ivroshe/api").appending(path: "a.txt")))
    }

    @Test("A workspace of several open in a Review dialog, or being merged or removed, is refused")
    func groupRefused() async throws {
        let fixture = try await groupFixture()
        try await fixture.commit("a.txt", in: "api")
        await fixture.review.groupFinish.beginGroupMerge(fixture.model)
        guard case .groupMerge? = fixture.review.dialog else {
            Issue.record("expected the Merge dialog, got \(String(describing: fixture.review.dialog))")
            return
        }
        let open = await fixture.merge()
        #expect(open.isError)
        #expect(open.text == "Not merged: \(fixture.model.name) is open in Review's Merge dialog.")
        #expect(fixture.review.notice == nil)
        fixture.review.closeDialog()

        let key = PathKey.normalized(fixture.model.path)
        fixture.root.removals.finishingByUser.insert(key)
        let busy = await fixture.merge()
        #expect(busy.isError)
        #expect(
            busy.text
                == "Not merged: \(fixture.model.name) is being merged or removed right now. Try again when that is done."
        )
        #expect(
            fixture.review.notice
                == .failure(
                    title: "\(fixture.model.name) not merged",
                    detail: "It is being merged or removed right now. Try again when that is done."
                )
        )
        fixture.root.removals.finishingByUser.remove(key)
        #expect(!fixture.disk.exists(fixture.disk.repo("ivroshe/api").appending(path: "a.txt")))
    }

    @Test("A workspace of several being merged and open in a Review dialog: the dialog refuses it, with no busy notice")
    func groupRefusedByDialogFirst() async throws {
        let fixture = try await groupFixture()
        try await fixture.commit("a.txt", in: "api")
        await fixture.review.groupFinish.beginGroupMerge(fixture.model)
        guard case .groupMerge? = fixture.review.dialog else {
            Issue.record("expected the Merge dialog, got \(String(describing: fixture.review.dialog))")
            return
        }
        let key = PathKey.normalized(fixture.model.path)
        fixture.root.removals.finishingByUser.insert(key)
        let open = await fixture.merge()
        #expect(open.text == "Not merged: \(fixture.model.name) is open in Review's Merge dialog.")
        #expect(fixture.review.notice == nil)
        fixture.root.removals.finishingByUser.remove(key)
    }
}
