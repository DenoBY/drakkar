import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// `delete_workspace` on real repositories: Review's Delete run for an agent, without a merge, and what an
/// agent left running in a workspace that Delete stops.
@Suite("delete_workspace", .serialized, .hangGuard)
@MainActor
struct DeleteWorkspaceToolTests {
    /// The token of the fake hook server: what this Drakkar's agents carry.
    private static let token = "t"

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
        var folder: String { workspace.path.lastPathComponent }
        var review: ReviewStore { disk.center.store(for: project) }
    }

    /// A synced agent file the main checkout keeps out of git.
    private static let skill = ".claude/skills/build/SKILL.md"

    /// A repository opened with one workspace; `commit` gives it a commit of its own, `merged` merges that
    /// into main from a terminal; `agentFiles` keeps ``skill`` out of git, so the workspace syncs it; `cut` stands
    /// between the app and this Mac's host; `hostPreferences` keeps the preferences on this Mac's host, as the app does.
    private func fixture(
        commit: Bool = false,
        merged: Bool = false,
        agentFiles: Bool = false,
        cut: CallCut? = nil,
        hostPreferences: Bool = false
    ) async throws -> Fixture {
        var transport: (@Sendable (any HostTransport) -> any HostTransport)?
        if let cut { transport = { cut.wrap($0) } }
        let disk = try await DiskWorkspaces(transport: transport, hostPreferences: hostPreferences)
        let repo = disk.repo()
        if agentFiles {
            try disk.write(".gitignore", ".claude/\n", in: repo)
            try await disk.commitAll("ignore", in: repo)
            try disk.write(Self.skill, "one\n", in: repo)
        }
        await disk.app.start(launchDirectory: nil)
        // The launcher holds the token agents carry.
        _ = await disk.app.hookListening.launcher?.value
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        if commit {
            try disk.write("work.txt", "work\n", in: workspace.path)
            try await disk.commitAll("work", in: workspace.path)
            if merged {
                let branch = try #require(workspace.branch)
                try await disk.git("merge", "--no-ff", "--quiet", "-m", "Merge work", branch, in: repo)
            }
            await project.refreshGit()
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

    private func delete(_ fixture: Fixture, _ arguments: [String: JSONValue], by agent: String? = nil) async
        -> MCPToolResult
    {
        await fixture.broker.call(
            tool: DrakkarMCPTools.deleteWorkspace,
            arguments: arguments,
            agentID: agent ?? fixture.mainAgent
        )
    }

    private func deleteByName(_ fixture: Fixture) async -> MCPToolResult {
        await delete(fixture, ["workspace": .string(fixture.name)])
    }

    /// Expects the call refused for `reason`, with the notice `notice` — `reason` when not given — and the workspace
    /// still there.
    private func expectRefused(_ result: MCPToolResult, _ fixture: Fixture, _ reason: String, notice: String? = nil) {
        #expect(result.isError)
        #expect(result.text == "Not deleted: \(reason)")
        #expect(fixture.review.notice == .failure(title: "\(fixture.name) not deleted", detail: notice ?? reason))
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    private static let deleted = "with its branch; the user can undo it in Drakkar for 2 minutes."

    /// Opens `shared.txt` of the workspace in the editor and types in it, autosave off: its edits are not on disk.
    private func unsavedFile(in fixture: Fixture) async throws -> (files: FilesStore, document: EditorDocument) {
        fixture.disk.app.appSettings.settings.autosave = false
        let files = FilesStore(
            project: fixture.project,
            services: FilesServices(
                files: DiskFiles(runner: fixture.disk.runner),
                languageServers: { _ in NoLanguageServers() }
            )
        )
        let document = files.open("shared.txt", in: fixture.workspace.path)
        #expect(await eventually { document.content == .text })
        files.edited(document, text: "typed\n")
        #expect(document.isDirty)
        return (files, document)
    }

    // MARK: - Deleted

    @Test("A Delete sends a rename the host has not had yet first: the host names the workspace to its creator by it")
    func renameGoesFirst() async throws {
        let fixture = try await fixture()
        let root = fixture.project.project.root
        let key = PathKey.normalized(fixture.workspace.path)
        fixture.disk.preferences.holdsUntilFlush.withLock { $0 = true }
        fixture.project.tabState.rename(fixture.workspace, to: "blocks-constructor")
        #expect(fixture.disk.preferences.entry(of: root)?.workspaceNames[key] == nil)
        _ = try await fixture.review.finish.deleteRequest(of: fixture.workspace, caller: "")
        #expect(fixture.disk.preferences.entry(of: root)?.workspaceNames[key] == "blocks-constructor")
    }

    @Test("A workspace merged into main goes with its branch as Review's Delete does; its tabs close, its agent's too")
    func deletesMerged() async throws {
        let fixture = try await fixture(commit: true, merged: true)
        // A claude typed in the workspace's shell, idle: its first event makes the pane an agent's.
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "ws", agentID: fixture.ownAgent))
        let shell = fixture.project.tabState.addTab(in: fixture.workspace.path, kind: .shell, start: nil)
        let result = await deleteByName(fixture)
        #expect(!result.isError, "\(result.text)")
        #expect(result.text == "Deleted \(fixture.name) \(Self.deleted)")
        #expect(!fixture.disk.exists(fixture.workspace.path))
        #expect(!fixture.project.tabs.contains { $0.workspacePath == fixture.workspace.path })
        #expect(!fixture.project.tabs.contains { $0 === shell })
        guard case .deleted(let title, _, .byAgent, _, let undo?)? = fixture.review.notice else {
            Issue.record("expected the deleted notice with Undo, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "\(fixture.workspace.name) deleted")
        #expect(undo.name == fixture.workspace.name)
    }

    @Test("A workspace without commits of its own goes too, its idle claude and a claude it runs no hindrance")
    func deletesWithoutCommits() async throws {
        let fixture = try await fixture()
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "ws", agentID: fixture.ownAgent))
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: "ws", agentID: fixture.ownAgent))
        // Claude Code as installed, run by a tab of this Drakkar: its child, so no one else's program.
        let claude = try await fixture.disk.startInstalledClaude(in: fixture.workspace.path)
        defer { claude.terminate() }
        let result = await deleteByName(fixture)
        #expect(result.text == "Deleted \(fixture.name) \(Self.deleted)")
        #expect(!fixture.disk.exists(fixture.workspace.path))
    }

    @Test("Its own workspace goes once the agent's turn ends; its tab closes, with no notice")
    func ownAfterTurn() async throws {
        let fixture = try await fixture()
        let tab = try #require(fixture.project.tabs(for: fixture.workspace).first)
        let app = fixture.disk.app
        app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: fixture.ownAgent))
        let result = await delete(fixture, [:], by: fixture.ownAgent)
        #expect(!result.isError, "\(result.text)")
        #expect(result.text == "\(fixture.name) is deleted with its branch when this turn ends.")
        #expect(fixture.disk.exists(fixture.workspace.path))

        app.handle(ClaudeHookEvent(name: .stop, sessionID: "ws", agentID: fixture.ownAgent))
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
        #expect(await eventually { !fixture.review.isRunning })
        #expect(!fixture.project.tabs.contains { $0 === tab })
        #expect(fixture.review.notice == nil)
    }

    @Test("Its own workspace merged during the turn carries its synced files as it goes, with their notice")
    func ownCarriesAfterTurn() async throws {
        let fixture = try await fixture(agentFiles: true)
        let (disk, project, workspace) = (fixture.disk, fixture.project, fixture.workspace)
        let app = disk.app
        app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: fixture.ownAgent))
        let result = await delete(fixture, [:], by: fixture.ownAgent)
        #expect(!result.isError, "\(result.text)")
        #expect(project.agentFilesCarry == nil)
        // The agent edits the skill and commits its work, which goes into main from a terminal before the turn ends.
        try disk.write(Self.skill, "one\ntwo\n", in: workspace.path)
        try disk.write("work.txt", "work\n", in: workspace.path)
        try await disk.commitAll("work", in: workspace.path)
        let branch = try #require(workspace.branch)
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "Merge work", branch, in: disk.repo())

        app.handle(ClaudeHookEvent(name: .stop, sessionID: "ws", agentID: fixture.ownAgent))
        #expect(await eventually { !disk.exists(workspace.path) })
        #expect(await eventually { project.agentFilesCarry != nil })
        let notice = try #require(project.agentFilesCarry)
        #expect(notice.carry.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(notice.copyName == workspace.name)
        #expect(notice.baseName == project.mainName)
        #expect(!notice.byUser)
        #expect(
            (try? String(contentsOf: disk.repo().appending(path: Self.skill), encoding: .utf8)) == "one\ntwo\n"
        )
    }

    @Test("What the host's Delete carried of its synced files is announced as the window's own carry, kept or gone")
    func hostCarryAnnounced() async throws {
        let fixture = try await fixture(agentFiles: true)
        let change = AgentFileChange(path: Self.skill, kind: .modified)
        await fixture.disk.app.deletes.take(
            DeleteEnded(
                project: fixture.repo,
                workspace: fixture.workspace.path,
                name: fixture.workspace.name,
                caller: fixture.ownAgent,
                folders: [],
                outcome: .kept(DeleteRefusal(reason: "\(fixture.workspace.name)'s agent is still working.")),
                carried: CarriedAgentFiles(
                    carry: AgentFilesCarry(direction: .toBase, carried: [change]),
                    base: fixture.repo
                )
            )
        )
        let notice = try #require(fixture.project.agentFilesCarry)
        #expect(notice.copy == fixture.workspace.path)
        #expect(notice.copyName == fixture.workspace.name)
        #expect(notice.baseName == fixture.project.mainName)
        #expect(notice.carry.carried == [change])
        #expect(!notice.byUser && notice.isWorkspace)
        #expect(
            fixture.review.notice
                == .failure(
                    title: "\(fixture.name) not deleted",
                    detail: "\(fixture.workspace.name)'s agent is still working."
                )
        )
    }

    @Test("Its own workspace that got a commit before the turn ended stays, with a notice naming no merge")
    func ownKeptAfterTurn() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: fixture.ownAgent))
        let result = await delete(fixture, [:], by: fixture.ownAgent)
        #expect(!result.isError, "\(result.text)")
        try fixture.disk.write("late.txt", "late\n", in: fixture.workspace.path)
        try await fixture.disk.commitAll("late", in: fixture.workspace.path)
        app.handle(ClaudeHookEvent(name: .stop, sessionID: "ws", agentID: fixture.ownAgent))
        #expect(await eventually { fixture.review.notice != nil && !fixture.review.isRunning })
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(
            fixture.review.notice == .failure(title: "\(fixture.name) not deleted", detail: "1 commit is not in main.")
        )
    }

    // MARK: - Refused

    @Test("Commits not merged into the branch it merges into keep it: the user confirms losing them in Review")
    func unmergedRefused() async throws {
        let fixture = try await fixture(commit: true)
        expectRefused(
            await deleteByName(fixture),
            fixture,
            "\(fixture.workspace.name) has 1 commit not merged into main. Ask the user to delete it from Review, confirming the loss."
        )
    }

    @Test("Its agent working or waiting for an answer keeps it")
    func busyAgentRefused() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: fixture.ownAgent))
        expectRefused(
            await deleteByName(fixture),
            fixture,
            "\(fixture.workspace.name)'s agent is still working.",
            notice: "Its agent is still working."
        )
        app.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: "ws", agentID: fixture.ownAgent, toolName: "Bash")
        )
        expectRefused(
            await deleteByName(fixture),
            fixture,
            "\(fixture.workspace.name)'s agent is still working.",
            notice: "Its agent is still working."
        )
    }

    @Test("Work left in a subagent's copy inside keeps it")
    func copyWorkRefused() async throws {
        let fixture = try await fixture()
        let branch = try #require(fixture.workspace.branch)
        let copy = try await fixture.disk.addClaudeCopy("agent-a1", base: branch, in: fixture.workspace.path)
        try fixture.disk.write("draft.txt", "draft\n", in: copy)
        await fixture.project.refreshGit()
        expectRefused(
            await deleteByName(fixture),
            fixture,
            "agent-a1 has 1 uncommitted file. Delete it from Review to confirm."
        )
    }

    @Test("A program outside Drakkar running there keeps it; the answer names it, and it runs on")
    func foreignProgramRefused() async throws {
        let fixture = try await fixture()
        let node = try await fixture.disk.startProcess(in: fixture.workspace.path, named: "node")
        defer { fixture.disk.stopProcess(node) }
        expectRefused(
            await deleteByName(fixture),
            fixture,
            "node (pid \(node)) runs in \(fixture.folder). Delete it from Review to confirm."
        )
        #expect(DiskWorkspaces.isRunning(node))
    }

    // MARK: - Who may

    @Test("A workspace's agent deletes no other workspace; the main checkout needs a name and is no workspace")
    func permission() async throws {
        let fixture = try await fixture()
        let other = try await fixture.disk.newWorkspace(in: fixture.project)
        let otherName = fixture.project.toolName(of: other)
        let refused = await delete(fixture, ["workspace": .string(otherName)], by: fixture.ownAgent)
        #expect(refused.isError)
        #expect(
            refused.text
                == "Only the agent in the main checkout deletes other workspaces; from \(fixture.name) you may delete "
                + "only \(fixture.name) itself and its child workspaces."
        )
        #expect(fixture.disk.exists(other.path))
        let unnamed = await delete(fixture, [:])
        #expect(
            unnamed.text
                == "`workspace` is required in the main checkout: a workspace's name as list_workspaces gives it."
        )
        let unknown = await delete(fixture, ["workspace": "ws-99"])
        #expect(unknown.text == "No workspace ws-99 in repo; list_workspaces shows the workspaces by name.")
        let main = await delete(fixture, ["workspace": "main"])
        #expect(main.text == "main is the project's main checkout: it cannot be deleted. Name a workspace.")
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    @Test("A workspace's agent deletes its child workspace at once")
    func childWorkspace() async throws {
        // This Mac's host knows the child by the name the window gave it.
        let fixture = try await fixture(hostPreferences: true)
        let task: JSONValue = ["task": "Do the form", "name": "form", "type": "feature"]
        let made = await fixture.broker.call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [task]],
            agentID: fixture.ownAgent
        )
        #expect(!made.isError, "\(made.text)")
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
        let child = try #require(fixture.project.children(of: fixture.workspace).first)
        let childAgent = try #require(fixture.project.tabs(for: child).first?.agentPane)
        #expect(await eventually { childAgent.command != nil })
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .stop, sessionID: childAgent.hookSession, agentID: childAgent.agentID)
        )
        let childName = fixture.project.toolName(of: child)
        let result = await delete(fixture, ["workspace": .string(childName)], by: fixture.ownAgent)
        #expect(result.text == "Deleted \(childName) \(Self.deleted)")
        #expect(!fixture.disk.exists(child.path))
        #expect(!fixture.project.tabs.contains { $0.agentPane === childAgent })
    }

    // MARK: - Left behind

    @Test("What an agent left running there is stopped, and the workspace deleted: tail | ugrep both go")
    func leftBehindStopped() async throws {
        let fixture = try await fixture()
        let pids = try await fixture.disk.startLeftBehind(
            in: fixture.workspace.path,
            ["tail", "ugrep"],
            token: Self.token
        )
        let result = await deleteByName(fixture)
        #expect(!result.isError, "\(result.text)")
        #expect(
            result.text.hasPrefix("Deleted \(fixture.name) \(Self.deleted)\nStopped what agents left running in it: ")
        )
        #expect(result.text.contains("ugrep (pid \(pids[1]))"))
        #expect(result.text.contains("(pid \(pids[0]))"))
        #expect(!fixture.disk.exists(fixture.workspace.path))
        #expect(pids.allSatisfy { !DiskWorkspaces.isRunning($0) })
    }

    @Test("A Delete refused after it stopped what an agent left running says those were stopped")
    func refusedAfterStopping() async throws {
        let fixture = try await fixture()
        let pids = try await fixture.disk.startLeftBehind(in: fixture.workspace.path, ["ugrep"], token: Self.token)
        // The workspace's agent starts a turn the moment ugrep is gone, before the removal's last check.
        let app = fixture.disk.app
        let agent = fixture.ownAgent
        fixture.disk.leftBehind.afterStop.withLock { hook in
            hook = { @MainActor in app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: agent))
            }
        }
        let result = await deleteByName(fixture)
        #expect(result.isError)
        #expect(
            result.text
                == "Not deleted: \(fixture.workspace.name)'s agent is still working. What agents left running there "
                + "was stopped first: ugrep (pid \(pids[0]))."
        )
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    @Test("A tab opened in a copy inside it after the host read the Delete keeps it: the window knows its tabs first")
    func copyTabbedMeanwhileRefused() async throws {
        let fixture = try await fixture()
        let branch = try #require(fixture.workspace.branch)
        let copy = try await fixture.disk.addClaudeCopy("agent-a1", base: branch, in: fixture.workspace.path)
        await fixture.project.refreshGit()
        let pids = try await fixture.disk.startLeftBehind(in: fixture.workspace.path, ["ugrep"], token: Self.token)
        // The user opens a tab in the copy once the host read what the Delete takes, before it asks the window.
        let project = fixture.project
        fixture.disk.leftBehind.afterStop.withLock { hook in
            hook = { @MainActor in _ = project.tabState.addTab(in: copy, kind: .shell, start: nil) }
        }
        let result = await deleteByName(fixture)
        #expect(result.isError)
        #expect(
            result.text
                == "Not deleted: agent-a1 is open in a tab. Delete it from Review to confirm. What agents left running "
                + "there was stopped first: ugrep (pid \(pids[0]))."
        )
        #expect(fixture.disk.exists(copy))
        #expect(fixture.project.tabs.contains { $0.workspacePath == copy })
    }

    @Test("A Delete the host never answered keeps its tabs closed and says it is unknown, not that nothing went")
    func unknownOutcome() async throws {
        let cut = CallCut()
        let fixture = try await fixture(cut: cut)
        let path = fixture.workspace.path
        let idleClaudeTypedInShell = ClaudeHookEvent(name: .sessionStart, sessionID: "ws", agentID: fixture.ownAgent)
        fixture.disk.app.handle(idleClaudeTypedInShell)
        // The connection drops once the window agreed to retire the tabs, before the host's answer comes.
        cut.arm(after: "workspace.deleteAfterTurn.retired")
        let call = Task { await deleteByName(fixture) }
        #expect(await eventually { cut.didCut })
        // The window's client gives up on the calls the connection took with it, as a server's does once it is gone.
        await fixture.disk.app.machines.thisMac.client.abandonPending()
        let result = await call.value
        #expect(result.isError)
        #expect(
            result.text
                == "Whether \(fixture.name) was deleted is unknown: Drakkar's host did not say. Check it with "
                + "list_workspaces."
        )
        #expect(
            fixture.review.notice
                == .failure(title: "\(fixture.name) may be deleted", detail: HostError.outcomeUnknown.sentence)
        )
        #expect(!fixture.project.tabs.contains { $0.workspacePath == path })
        #expect(fixture.review.finish.deletingInHost.isEmpty)
        #expect(!fixture.project.removals.removingWorktrees.contains(PathKey.normalized(path)))
        cut.heal()
        // The host did run it, and tells how it ended once the window is back: the notice says it went, with Undo.
        #expect(await eventually { !fixture.disk.exists(path) })
        #expect(
            await eventually {
                if case .deleted? = fixture.review.notice { true } else { false }
            }
        )
        #expect(fixture.review.finish.unknownInHost.isEmpty)
        guard case .deleted(let title, _, .byAgent, _, let undo?)? = fixture.review.notice else {
            Issue.record("expected the deleted notice with Undo, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "\(fixture.workspace.name) deleted")
        #expect(fixture.disk.app.workspaceTrash.trash.holds(undo.batch))
    }

    @Test("A window cut off before it answers the host's ask keeps the workspace: an answer that did not come is no")
    func cutBeforeTheAnswer() async throws {
        let cut = CallCut()
        let fixture = try await fixture(cut: cut)
        let path = fixture.workspace.path
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "ws", agentID: fixture.ownAgent))
        // The connection drops as the window would say its tabs may close: the host never hears it.
        cut.arm(before: "workspace.deleteAfterTurn.retired")
        let call = Task { await deleteByName(fixture) }
        #expect(await eventually { cut.didCut })
        await fixture.disk.app.machines.thisMac.client.abandonPending()
        let result = await call.value
        #expect(
            result.text
                == "Whether \(fixture.name) was deleted is unknown: Drakkar's host did not say. Check it with "
                + "list_workspaces."
        )
        cut.heal()
        // The host kept it for the client that left unanswered, and tells so once the window is back: its agents come
        // back and the notice says why. The window forgets the Delete before it shows the end, across an await: the end is
        // shown once its agents are back.
        #expect(await eventually { fixture.review.finish.unknownInHost.isEmpty })
        #expect(fixture.disk.exists(path))
        #expect(
            await eventually { fixture.project.tabs.contains { $0.workspacePath == path } }
        )
        let kept = ReviewNotice.failure(
            title: ReviewFinish.keptTitle(fixture.workspace.name, merged: false),
            detail: "Drakkar did not answer whether its tabs there may close. Delete it from Review."
        )
        #expect(await eventually { fixture.review.notice == kept })
    }

    @Test("A Delete call cancelled before it reached the host deleted nothing: it says so, and no end is awaited")
    func cancelledBeforeTheHost() async throws {
        let cut = CallCut()
        let fixture = try await fixture(cut: cut)
        // The connection is down before the Delete is asked for: its call waits for the next one.
        cut.arm(after: "workspace.dialogs")
        let told = Task { try? await fixture.disk.app.deletes.hostDeletes.tell(dialogs: [:]) }
        #expect(await eventually { cut.didCut })
        // The next connection stalls in its handshake: the app is connecting, and the Delete's call waits for it.
        cut.stall()
        #expect(await eventually { cut.stalledSends > 0 })
        let call = Task { await deleteByName(fixture) }
        #expect(await eventually { !fixture.review.finish.askedInHost.isEmpty })
        call.cancel()
        let result = await call.value
        #expect(result.isError)
        #expect(result.text == "Not deleted: \(HostError.cancelled.sentence)")
        #expect(fixture.review.finish.askedInHost.isEmpty)
        #expect(fixture.review.finish.unknownInHost.isEmpty)
        #expect(fixture.disk.exists(fixture.workspace.path))
        cut.heal()
        await told.value
    }

    @Test("Another client's Delete at the end of its agent's turn that keeps it gives back the agents that retired")
    func anotherClientsDeferredDeleteKept() async throws {
        let fixture = try await fixture()
        let path = fixture.workspace.path
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "ws", agentID: fixture.ownAgent))
        let tab = try #require(fixture.project.tabs(for: fixture.workspace).first)
        // A pane the window never placed: another client's agent left its Delete to the end of its turn.
        await fixture.disk.app.deletes.answer(
            DeleteRetiring(
                id: UUID(),
                project: fixture.repo,
                workspace: path,
                name: "ws-1",
                caller: "elsewhere",
                folders: [path],
                batch: UUID()
            )
        )
        #expect(!fixture.project.tabs.contains { $0 === tab })
        await fixture.disk.app.deletes.take(
            DeleteEnded(
                project: fixture.repo,
                workspace: path,
                name: fixture.workspace.name,
                caller: "elsewhere",
                folders: [],
                outcome: .kept(DeleteRefusal(.targetChanged, of: fixture.workspace.name))
            )
        )
        #expect(fixture.project.tabs(for: fixture.workspace).contains { $0.agentPane?.agentID == fixture.ownAgent })
        #expect(fixture.review.finish.retiredForOthers.isEmpty)
        #expect(
            fixture.review.notice
                == .failure(
                    title: ReviewFinish.keptTitle(fixture.workspace.name, merged: false),
                    detail: "Its merge target changed meanwhile."
                )
        )
    }

    @Test("Another client's Delete of it now retires the window's tabs there, and its end is shown as the host's")
    func anotherClientsDelete() async throws {
        let fixture = try await fixture()
        let path = fixture.workspace.path
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "ws", agentID: fixture.ownAgent))
        // An id the window never gave: another client asked the host for it.
        let request = try await fixture.review.finish.deleteRequest(of: fixture.workspace, caller: "elsewhere")
        let done = try await fixture.disk.app.deletes.hostDeletes.deleteNow(request, id: UUID(), undo: .seconds(60))
        guard case .removed = done.outcome else {
            Issue.record("expected the removal, got \(done.outcome)")
            return
        }
        #expect(!fixture.disk.exists(path))
        #expect(!fixture.project.tabs.contains { $0.workspacePath == path })
        #expect(await eventually { fixture.project.workspace(at: path) == nil })
    }

    @Test(
        "A Delete the host tells the end of is the user's without a calling agent; a branch that stays makes it partial",
        arguments: ["", "elsewhere"]
    )
    func endNamesWhoDeleted(caller: String) async throws {
        let fixture = try await fixture()
        let moved = SetAsideScripts(file: ".drakkar/workspace/teardown.sh", folder: ".drakkar.kept")
        let explained = RemovalStepResult(step: .teardown(fixture.workspace.path), outcome: .done, setAside: moved)
        let kept = RemovalStepResult(
            step: .keepBranch("feature/x", uniqueCommits: 1),
            outcome: .keptBranch(uniqueCommits: 1)
        )
        let whole: DeletedKind = caller.isEmpty ? .byUser : .byAgent
        for (steps, expected) in [([explained], whole), ([explained, kept], .partial)] {
            await fixture.disk.app.deletes.take(
                DeleteEnded(
                    project: fixture.repo,
                    workspace: fixture.workspace.path,
                    name: fixture.workspace.name,
                    caller: caller,
                    folders: [],
                    outcome: .removed(result: RemovalResult(steps: steps), batch: UUID()),
                    delete: UUID()
                )
            )
            guard case .deleted(_, _, let kind, _, _)? = fixture.review.notice else {
                Issue.record("expected the deleted notice, got \(String(describing: fixture.review.notice))")
                return
            }
            #expect(kind == expected)
        }
    }

    @Test("Another client's Delete that keeps it after its tabs retired gives their agents back, unannounced")
    func anotherClientsDeleteKept() async throws {
        let fixture = try await fixture()
        let path = fixture.workspace.path
        fixture.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "ws", agentID: fixture.ownAgent))
        let tab = try #require(fixture.project.tabs(for: fixture.workspace).first)
        // As the window answered the host's ask of that Delete.
        let id = UUID()
        let batch = UUID()
        fixture.project.tabState.retireTabs(at: [PathKey.normalized(path)], batch: batch)
        fixture.review.finish.retiredForOthers[.now(id)] = (batch, [path])
        #expect(!fixture.project.tabs.contains { $0 === tab })
        await fixture.disk.app.deletes.take(
            DeleteEnded(
                project: fixture.repo,
                workspace: path,
                name: fixture.workspace.name,
                caller: "elsewhere",
                folders: [],
                outcome: .kept(DeleteRefusal(reason: "\(fixture.workspace.name) is open in Review's Merge dialog.")),
                delete: id
            )
        )
        #expect(fixture.project.tabs(for: fixture.workspace).contains { $0.agentPane?.agentID == fixture.ownAgent })
        #expect(fixture.review.notice == nil)
        #expect(fixture.review.finish.retiredForOthers.isEmpty)
    }

    /// Gives Review a draft and a picked base on the workspace, and a note on it unless `note` is false.
    ///
    /// - Returns: The workspace's key in Review.
    private func reviewWork(on fixture: Fixture, note: Bool = true) -> String {
        let review = fixture.review
        let key = ReviewStore.key(fixture.workspace)
        if note {
            review.notebook.notesByCopy[key] = [
                LineNote(note: ReviewNote(path: "shared.txt", line: 1, code: "one", text: "Why?"), onRemovedLine: false)
            ]
        }
        review.notebook.draftPlaces[key] = [
            "shared.txt": NoteDraft.Place(line: 1, onRemovedLine: false, rowText: "one")
        ]
        review.notebook.draftTexts[key] = ["shared.txt": "Half"]
        review.memory.pickedBases[key] = "main"
        return key
    }

    @Test("Review's notes, drafts and base of a workspace whose tabs retired stay once the host keeps it")
    func reviewStaysWhenKept() async throws {
        let fixture = try await fixture()
        let path = fixture.workspace.path
        let key = reviewWork(on: fixture)
        let id = UUID()
        let batch = UUID()
        fixture.disk.app.deletes.retire([key], batch: batch, in: fixture.project)
        fixture.review.finish.retiredForOthers[.now(id)] = (batch, [path])
        await fixture.disk.app.deletes.take(
            DeleteEnded(
                project: fixture.repo,
                workspace: path,
                name: fixture.workspace.name,
                caller: "elsewhere",
                folders: [],
                outcome: .kept(DeleteRefusal(reason: "\(fixture.workspace.name) is open in Review's Merge dialog.")),
                delete: id
            )
        )
        #expect(fixture.review.notebook.notesByCopy[key]?.map(\.note.text) == ["Why?"])
        #expect(fixture.review.notebook.draftTexts[key] == ["shared.txt": "Half"])
        #expect(fixture.review.notebook.draftPlaces[key] != nil)
        #expect(fixture.review.memory.pickedBases[key] == "main")
    }

    @Test("Review forgets the drafts and base of a workspace once the host's Delete removed its folder")
    func reviewForgottenWhenRemoved() async throws {
        let fixture = try await fixture()
        let path = fixture.workspace.path
        // A note would keep it from another client's Delete.
        let key = reviewWork(on: fixture, note: false)
        let request = try await fixture.review.finish.deleteRequest(of: fixture.workspace, caller: "elsewhere")
        let done = try await fixture.disk.app.deletes.hostDeletes.deleteNow(request, id: UUID(), undo: .seconds(60))
        guard case .removed = done.outcome else {
            Issue.record("expected the removal, got \(done.outcome)")
            return
        }
        #expect(await eventually { fixture.review.memory.pickedBases[key] == nil })
        #expect(fixture.review.notebook.draftTexts[key] == nil)
        #expect(fixture.review.notebook.draftPlaces[key] == nil)
        #expect(!fixture.disk.exists(path))
    }

    @Test("At a squashed tip its own workspace is not left to the turn's end once the branch got a commit")
    func ownSquashedMovedOn() async throws {
        let fixture = try await fixture(commit: true)
        let squashed = try await fixture.disk.git("rev-parse", "HEAD", in: fixture.workspace.path)
        fixture.workspace.markMerged(tip: squashed)
        try fixture.disk.write("late.txt", "late\n", in: fixture.workspace.path)
        try await fixture.disk.commitAll("late", in: fixture.workspace.path)
        let result = await delete(fixture, [:], by: fixture.ownAgent)
        expectRefused(
            result,
            fixture,
            "\(fixture.workspace.name) has 2 commits not merged into main. Ask the user to delete it from Review, "
                + "confirming the loss."
        )
        #expect(fixture.review.finish.deferredInHost.isEmpty)
    }

    @Test("The answer names what agents left running that Delete stopped, and what runs on")
    func answerNamesStopped() {
        var deletion = AgentDelete(outcome: .deleted, workspace: "cart")
        deletion.stopped = ["ugrep (pid 2)"]
        deletion.stillRunning = ["tail (pid 1)"]
        #expect(
            deletion.answer(undo: TrashKeeper.undoWindow)
                == "Deleted cart \(Self.deleted)\nStopped what agents left running in it: ugrep (pid 2).\n"
                + "Did not stop, and runs on in Drakkar's trash: tail (pid 1)."
        )
    }

    @Test("A file unsaved in the editor there keeps it, and the answer says so")
    func unsavedRefused() async throws {
        let fixture = try await fixture()
        let (files, document) = try await unsavedFile(in: fixture)
        expectRefused(
            await deleteByName(fixture),
            fixture,
            "\(fixture.workspace.name) has 1 unsaved file.",
            notice: "It has 1 unsaved file."
        )
        #expect(files.tabs.contains { $0 === document })
        #expect(document.isDirty)
    }

    @Test(
        "Review's Delete lists the files unsaved in the editor; Save writes them, and they are uncommitted files then"
    )
    func unsavedSavedFromDialog() async throws {
        let fixture = try await fixture()
        let (files, document) = try await unsavedFile(in: fixture)
        let review = fixture.review
        await review.finish.beginDelete(fixture.workspace)
        guard case .delete(let facts)? = review.dialog else {
            Issue.record("expected the Delete dialog, got \(String(describing: review.dialog))")
            return
        }
        #expect(facts.unsavedFiles.map(\.path) == ["shared.txt"])
        #expect(facts.uncommitted.isEmpty)

        await review.finish.saveUnsavedFiles()
        guard case .delete(let fresh)? = review.dialog else {
            Issue.record("expected the Delete dialog again, got \(String(describing: review.dialog))")
            return
        }
        #expect(fresh.unsavedFiles.isEmpty)
        #expect(fresh.unsavedFailure == nil)
        #expect(fresh.uncommitted == ["shared.txt"])
        #expect(!document.isDirty)
        #expect(read("shared.txt", in: fixture.workspace.path) == "typed\n")
        _ = files
    }

    @Test("Review's Delete with the work tick takes the unsaved files it listed with their tabs, and only those")
    func unsavedAgreedInDialog() async throws {
        let fixture = try await fixture()
        let (files, document) = try await unsavedFile(in: fixture)
        let review = fixture.review
        await review.finish.beginDelete(fixture.workspace)
        guard case .delete(let facts)? = review.dialog else {
            Issue.record("expected the Delete dialog, got \(String(describing: review.dialog))")
            return
        }
        var choice = facts.defaultChoice
        choice.confirmedLosingWork = true

        // Text typed in another tab after the dialog read is no part of what the user agreed to lose.
        let later = files.open("shared.txt", in: fixture.workspace.path, mode: .newTab)
        #expect(await eventually { later.content == .text })
        files.edited(later, text: "typed later\n")
        await review.finish.runDelete(choice: choice)
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(
            review.notice
                == .failure(
                    title: "\(fixture.workspace.name) not deleted",
                    detail: "It has 1 unsaved file."
                )
        )
        #expect(files.tabs.contains { $0 === document })

        files.edited(later, text: "one\n")
        await review.finish.beginDelete(fixture.workspace)
        guard case .delete(let again)? = review.dialog else {
            Issue.record("expected the Delete dialog, got \(String(describing: review.dialog))")
            return
        }
        var agreed = again.defaultChoice
        agreed.confirmedLosingWork = true
        await review.finish.runDelete(choice: agreed)
        #expect(!fixture.disk.exists(fixture.workspace.path))
        #expect(!files.tabs.contains { $0 === document })
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    @Test("Review's Delete asks nothing for what an agent left running there, lists it and stops it first")
    func leftBehindStoppedByDialog() async throws {
        let fixture = try await fixture()
        let pids = try await fixture.disk.startLeftBehind(in: fixture.workspace.path, ["ugrep"], token: Self.token)
        let review = fixture.review
        await review.finish.beginDelete(fixture.workspace)
        guard case .delete(let facts)? = review.dialog else {
            Issue.record("expected the Delete dialog, got \(String(describing: review.dialog))")
            return
        }
        #expect(facts.outcome == .ready)
        #expect(facts.stoppedFirst.map(\.pid) == pids)
        #expect(facts.stoppedFirst.map(\.name) == ["ugrep"])
        await review.finish.runDelete(choice: facts.defaultChoice)
        #expect(!fixture.disk.exists(fixture.workspace.path))
        #expect(!DiskWorkspaces.isRunning(pids[0]))
    }

    @Test("A program without this Drakkar's token is someone else's: the dialog asks, the tool refuses, it runs on")
    func withoutTokenAsked() async throws {
        let fixture = try await fixture()
        let mine = try await fixture.disk.startLeftBehind(in: fixture.workspace.path, ["ugrep"], token: nil)
        let other = try await fixture.disk.startLeftBehind(in: fixture.workspace.path, ["rg"], token: "another")
        let review = fixture.review
        await review.finish.beginDelete(fixture.workspace)
        guard case .delete(let facts)? = review.dialog, case .needsConfirmation(let summary) = facts.outcome else {
            Issue.record("expected the Delete dialog asking, got \(String(describing: review.dialog))")
            return
        }
        #expect(summary.isBusy)
        #expect(facts.stoppedFirst.isEmpty)
        review.closeDialog()

        let result = await deleteByName(fixture)
        #expect(result.isError)
        #expect(result.text.hasSuffix("runs in \(fixture.folder). Delete it from Review to confirm."), "\(result.text)")
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(DiskWorkspaces.isRunning(mine[0]))
        #expect(DiskWorkspaces.isRunning(other[0]))
    }
}
