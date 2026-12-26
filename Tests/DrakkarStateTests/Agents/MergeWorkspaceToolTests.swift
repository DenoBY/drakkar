import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The session of the claude typed in the workspace's shell.
private let workspaceSession = "5ebf7c93-4d6f-4b8c-9dae-2f3a4b5c6d7e"

/// How long this Mac's host waits after an agent's turn ended before the Delete it deferred runs.
private let turnSettle = Duration.seconds(1)

/// `merge_workspace` on real repositories: Review's Merge run for an agent, its answer and its notices.
@Suite("merge_workspace", .serialized, .hangGuard)
@MainActor
struct MergeWorkspaceToolTests {
    private static let skill = ".claude/skills/build/SKILL.md"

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
    }

    /// A repository opened with one workspace that has a commit of its own.
    ///
    /// `agentFiles` keeps `.claude/` out of git with a skill on disk first. A `runner` runs the git of this Mac's
    /// host, which then tells the app of no change on disk: only the test refreshes it. `gitThroughHost` makes the
    /// workspaces through this Mac's host, as the app does: the host knows a child an agent asked for from its
    /// creation, not only once its watch of the folders tells of the new worktree.
    private func fixture(
        agentFiles: Bool = false,
        commit: Bool = true,
        turns: AgentTurnTimings = AgentTurnTimings(),
        runner: SteppingInRunner? = nil,
        gitThroughHost: Bool = false
    ) async throws -> Fixture {
        // This Mac's host keeps the preferences, as the app's does: it knows the names the window gives.
        let disk = try await DiskWorkspaces(
            serviceRunner: runner,
            gitThroughHost: gitThroughHost || runner != nil,
            turns: turns,
            hostWatchesFolders: runner == nil,
            hostPreferences: true
        )
        let repo = disk.repo()
        if agentFiles {
            try disk.write(".gitignore", ".claude/\n", in: repo)
            try await disk.commitAll("ignore", in: repo)
            try disk.write(Self.skill, "one\ntwo\nthree\nfour\n", in: repo)
        }
        await disk.app.start(launchDirectory: nil)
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

    private func merge(
        _ fixture: Fixture,
        _ arguments: [String: JSONValue],
        by agent: String? = nil
    ) async -> MCPToolResult {
        await fixture.broker.call(
            tool: DrakkarMCPTools.mergeWorkspace,
            arguments: arguments,
            agentID: agent ?? fixture.mainAgent
        )
    }

    /// Waits until this Mac's host took the hooks played so far: it follows the agent's turn, which the merge reads,
    /// apart from the window, and a merge called at once may meet the turn before them.
    private func hostTookHooks(_ fixture: Fixture) async {
        #expect(await eventually { !fixture.disk.app.holdsPlayedHooks })
        await fixture.disk.played.engine.withLock { $0 }?.waitForQueued()
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    private func head(_ folder: URL, _ disk: DiskWorkspaces) async throws -> String {
        try await disk.git("rev-parse", "HEAD", in: folder)
    }

    // MARK: - Merged

    @Test("The main checkout's agent merges a workspace as Review does: a merge commit, the merged notice")
    func merged() async throws {
        let fixture = try await fixture()
        let result = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text == "Merged \(fixture.workspace.name) into main: 1 commit, 1 file.")
        #expect(read("work.txt", in: fixture.repo) == "work\n")
        let parents = try await fixture.disk.git("rev-list", "--parents", "-n", "1", "HEAD", in: fixture.repo)
        #expect(parents.split(separator: " ").count == 3)
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(fixture.workspace.isMerged)
        guard case .merged(_, let target, 1, 1, false, nil, _, _, nil, _)? = fixture.review.notice else {
            Issue.record("expected the merged notice, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(target == "main")
    }

    @Test("A merge commit git refuses merges nothing; the answer is git's own words")
    func gitRefusedMerge() async throws {
        let fixture = try await fixture()
        let hook = fixture.repo.appending(path: ".git/hooks/pre-merge-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'no merges today' >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
        let mainHead = try await head(fixture.repo, fixture.disk)

        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])

        #expect(result.isError)
        #expect(result.text == "Not merged: no merges today", "\(result.text)")
        #expect(try await head(fixture.repo, fixture.disk) == mainHead)
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    @Test("The merge commit is titled with the branch's first commit, not a later fix; a blank title keeps it")
    func titledWithFirstCommit() async throws {
        let fixture = try await fixture()
        try fixture.disk.write("work.txt", "work\nwrapped\n", in: fixture.workspace.path)
        try await fixture.disk.commitAll("Long lines wrap", in: fixture.workspace.path)
        await refresh(fixture.project)
        let result = await merge(fixture, ["workspace": .string(fixture.name), "title": " \n"])
        #expect(!result.isError, "\(result.text)")
        let branch = try #require(fixture.workspace.branch)
        #expect(try await fixture.disk.git("log", "-1", "--format=%B", in: fixture.repo) == "Merge \(branch): work")
    }

    @Test("A title replaces the subject of the merge commit; one of several lines merges nothing")
    func titleGiven() async throws {
        let fixture = try await fixture()
        let mainHead = try await head(fixture.repo, fixture.disk)
        let refused = await merge(fixture, ["workspace": .string(fixture.name), "title": "Add\nthe work"])
        #expect(refused.isError)
        #expect(refused.text == "`title` must be one line. Nothing was merged.")
        #expect(try await head(fixture.repo, fixture.disk) == mainHead)

        let result = await merge(fixture, ["workspace": .string(fixture.name), "title": "  Add the work "])
        #expect(!result.isError, "\(result.text)")
        let branch = try #require(fixture.workspace.branch)
        let body = try await fixture.disk.git("log", "-1", "--format=%B", in: fixture.repo)
        #expect(body == "Merge \(branch): Add the work")
    }

    @Test("delete: true deletes the merged workspace and its branch; its tabs close, its agent's too")
    func mergedAndDeleted() async throws {
        let fixture = try await fixture()
        // A claude typed in the workspace's shell: its first event makes the pane an agent's.
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: workspaceSession, agentID: fixture.ownAgent)
        )
        let shell = fixture.project.tabState.addTab(in: fixture.workspace.path, kind: .shell, start: nil)
        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!result.isError, "\(result.text)")
        #expect(
            result.text
                == "Merged \(fixture.workspace.name) into main: 1 commit, 1 file.\n"
                + "Deleted \(fixture.workspace.name) with its branch."
        )
        #expect(!fixture.disk.exists(fixture.workspace.path))
        #expect(!fixture.project.tabs.contains { $0.workspacePath == fixture.workspace.path })
        #expect(!fixture.project.tabs.contains { $0 === shell })
        #expect(read("work.txt", in: fixture.repo) == "work\n")
        guard case .merged(_, _, _, _, true, _, _, _, _, _)? = fixture.review.notice else {
            Issue.record(
                "expected the merged notice with the deletion, got \(String(describing: fixture.review.notice))"
            )
            return
        }
    }

    @Test("delete: true deletes a workspace whose tab runs Claude Code as its version file")
    func deletedWithInstalledClaude() async throws {
        let fixture = try await fixture()
        let claude = try await fixture.disk.startInstalledClaude(in: fixture.workspace.path)
        defer { claude.terminate() }
        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.contains("Deleted \(fixture.workspace.name) with its branch."))
        #expect(!fixture.disk.exists(fixture.workspace.path))
    }

    @Test("delete: true keeps a workspace a program outside Drakkar runs in, and names the program")
    func keptForProgramInside() async throws {
        let fixture = try await fixture()
        let node = try await fixture.disk.startProcess(in: fixture.workspace.path, named: "node")
        defer { fixture.disk.stopProcess(node) }
        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!result.isError, "\(result.text)")
        let folder = fixture.workspace.path.lastPathComponent
        let reason = "node (pid \(node)) runs in \(folder). Delete it from Review to confirm."
        #expect(result.text.contains("\(fixture.workspace.name) was kept, not deleted: \(reason)"), "\(result.text)")
        #expect(fixture.disk.exists(fixture.workspace.path))
        guard case .failure(let title, let detail)? = fixture.review.notice else {
            Issue.record("expected the kept notice, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "Merged; \(fixture.workspace.name) kept")
        #expect(detail == reason)
    }

    @Test("delete: true keeps a workspace with unsent review notes, merges it and says why")
    func keptWithReason() async throws {
        let fixture = try await fixture()
        let review = fixture.review
        review.pick(fixture.workspace)
        _ = await eventually { review.target === fixture.workspace && !review.isLoading }
        review.notebook.addNote(path: "work.txt", line: 1, onRemovedLine: false, code: "work", text: "Rename it")
        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.hasPrefix("Merged"))
        #expect(
            result.text.contains(
                "\(fixture.workspace.name) was kept, not deleted: \(fixture.workspace.name) has 1 unsent review note."
            )
        )
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(read("work.txt", in: fixture.repo) == "work\n")
        guard case .failure(let title, let detail)? = review.notice else {
            Issue.record("expected the kept notice, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "Merged; \(fixture.workspace.name) kept")
        #expect(detail == "It has 1 unsent review note.")
    }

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
        return (files, document)
    }

    @Test("delete: true keeps a workspace with a file unsaved in the editor, merges it and says why")
    func keptForUnsavedFile() async throws {
        let fixture = try await fixture()
        let (files, document) = try await unsavedFile(in: fixture)
        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!result.isError, "\(result.text)")
        #expect(
            result.text.contains(
                "\(fixture.workspace.name) was kept, not deleted: \(fixture.workspace.name) has 1 unsaved file."
            )
        )
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(files.tabs.contains { $0 === document })
        #expect(document.isDirty)
    }

    @Test("The Merge dialog lists the files unsaved there, and Delete workspace after merge takes them as it said")
    func unsavedInMergeDialog() async throws {
        let fixture = try await fixture()
        let (files, document) = try await unsavedFile(in: fixture)
        let review = fixture.review
        await review.finish.beginMerge(fixture.workspace)
        guard case .merge(let facts)? = review.dialog else {
            Issue.record("expected the Merge dialog, got \(String(describing: review.dialog))")
            return
        }
        #expect(facts.unsavedInWorkspace.map(\.path) == ["shared.txt"])
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
        #expect(!files.tabs.contains { $0 === document })
    }

    @Test("Uncommitted changes in the workspace refuse the merge: nothing goes in")
    func uncommittedRefused() async throws {
        let fixture = try await fixture()
        try fixture.disk.write("draft.txt", "draft\n", in: fixture.workspace.path)
        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(result.isError)
        #expect(
            result.text
                == "Not merged: \(fixture.workspace.name) has uncommitted changes: draft.txt. Commit them first."
        )
        #expect(read("work.txt", in: fixture.repo) == nil)
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    @Test("A workspace's agent cannot merge its own workspace while another agent there works")
    func refusedWhileAnotherOwnAgentWorks() async throws {
        let fixture = try await fixture()
        let second = try #require(
            fixture.project.tabState.addTab(in: fixture.workspace.path, kind: .shell, start: nil).orderedPanes.first
        )
        fixture.disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "own", agentID: fixture.ownAgent))
        fixture.disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "second", agentID: second.agentID))
        let result = await merge(fixture, [:], by: fixture.ownAgent)
        #expect(result.text == "Not merged: \(fixture.workspace.name)'s agent is still working.")
        #expect(read("work.txt", in: fixture.repo) == nil)
    }

    /// Has the workspace's agent, working, make child `form` with `create_workspaces`; returns the child's
    /// agent pane once it works and holds the workspace's agent.
    ///
    /// The fixture makes its workspaces through this Mac's host (`gitThroughHost`): else the host counts the child
    /// only once its watch of the folders tells of it, which lags behind under load.
    private func workingChild(_ fixture: Fixture) async throws -> PaneModel {
        let app = fixture.disk.app
        app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: workspaceSession, agentID: fixture.ownAgent))
        let earlier = Set(fixture.project.workspaces.map(\.path))
        let made = await fixture.broker.call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]],
            agentID: fixture.ownAgent
        )
        #expect(!made.isError, "\(made.text)")
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
        let child = try #require(fixture.project.workspaces.first { !earlier.contains($0.path) })
        let pane = try #require(fixture.project.tabs(for: child).first?.agentPane)
        #expect(await eventually { pane.command != nil })
        app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID))
        let own = try #require(app.place(ofAgent: fixture.ownAgent)?.pane)
        #expect(await eventually { own.holdingWorkspaces == 1 })
        return pane
    }

    @Test("A workspace whose agent waits for the workspaces it created is not merged, and the answer says so")
    func refusedWhileItsAgentWaitsForWorkspaces() async throws {
        let fixture = try await fixture(gitThroughHost: true)
        _ = try await workingChild(fixture)
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: fixture.ownAgent))
        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(result.isError)
        #expect(result.text == "Not merged: \(fixture.workspace.name)'s agent is waiting for 1 workspace.")
        #expect(read("work.txt", in: fixture.repo) == nil)
    }

    @Test("A workspace whose agent still runs a background shell is not merged; the answer and notice say what runs")
    func refusedWhileItsAgentRunsBackgroundTasks() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        let shell = #"{"id":"b1","type":"shell","status":"running","description":"checks","command":"make"}"#
        let server = #"{"id":"b2","type":"shell","status":"running","description":"server","command":"npm run dev"}"#
        let monitor = #"{"id":"m1","type":"monitor","status":"running","description":"logs"}"#
        let subagent = #"{"id":"a1","type":"subagent","status":"running","description":"Docs"}"#
        let name = fixture.workspace.name
        let cases = [
            ([shell], "\(name)'s agent still runs a background shell.", "Its agent still runs a background shell."),
            (
                [shell, server], "\(name)'s agent still runs 2 background shells.",
                "Its agent still runs 2 background shells."
            ),
            (
                [shell, server, monitor], "\(name)'s agent still runs 3 background tasks.",
                "Its agent still runs 3 background tasks."
            ),
            ([subagent, shell], "\(name)'s agent is still working.", "Its agent is still working."),
        ]
        for (tasks, reason, notice) in cases {
            app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: workspaceSession, agentID: fixture.ownAgent))
            let stop =
                #"{"hook_event_name":"Stop","session_id":"\#(workspaceSession)","stop_hook_active":false,"#
                + #""background_tasks":[\#(tasks.joined(separator: ","))]}"#
            app.handle(try ClaudeHookEvent(json: Data(stop.utf8), agentID: fixture.ownAgent))
            await hostTookHooks(fixture)
            let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
            #expect(result.isError)
            #expect(result.text == "Not merged: \(reason)")
            #expect(fixture.review.notice == .failure(title: "\(fixture.name) not merged", detail: notice))
        }
        #expect(read("work.txt", in: fixture.repo) == nil)

        // The shell is done: woken by its result, the agent ends its turn with nothing in flight.
        app.handle(
            ClaudeHookEvent(
                name: .userPromptSubmit,
                sessionID: workspaceSession,
                agentID: fixture.ownAgent,
                prompt: "<task-notification> <task-id>b1</task-id> </task-notification>"
            )
        )
        let done =
            #"{"hook_event_name":"Stop","session_id":"\#(workspaceSession)","stop_hook_active":false,"background_tasks":[]}"#
        app.handle(try ClaudeHookEvent(json: Data(done.utf8), agentID: fixture.ownAgent))
        await hostTookHooks(fixture)
        let merged = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(!merged.isError, "\(merged.text)")
    }

    @Test("Deleting its own workspace waits for the agent's background shell: its result wakes the agent")
    func ownDeleteAfterBackgroundShell() async throws {
        let fixture = try await fixture()
        let agent = fixture.ownAgent
        let app = fixture.disk.app
        func post(_ json: String) throws {
            app.handle(try ClaudeHookEvent(json: Data(json.utf8), agentID: agent))
        }
        let session = #""session_id":"\#(workspaceSession)","cwd":"/tmp/ws""#
        let running = #"[{"id":"b1","type":"shell","status":"running","description":"checks","command":"make"}]"#
        try post(#"{"hook_event_name":"UserPromptSubmit",\#(session),"prompt":"merge it once the checks pass"}"#)
        let result = await merge(fixture, ["delete": true], by: agent)
        #expect(result.text.contains("Deleted when this turn ends."), "\(result.text)")
        try post(#"{"hook_event_name":"Stop",\#(session),"stop_hook_active":false,"background_tasks":\#(running)}"#)
        // Longer than the turn's settle: the deletion would have run by now.
        try await Task.sleep(for: turnSettle + .milliseconds(500))
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(fixture.review.finish.deferredInHost[agent] != nil)

        let wakeUp = #"<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n</task-notification>"#
        try post(#"{"hook_event_name":"UserPromptSubmit",\#(session),"prompt":"\#(wakeUp)"}"#)
        #expect(fixture.review.finish.deferredInHost[agent] != nil)
        try post(#"{"hook_event_name":"Stop",\#(session),"stop_hook_active":false,"background_tasks":[]}"#)
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
    }

    @Test("Deleting its own workspace waits for the workspaces its agent created too, then runs")
    func ownDeleteAfterChildWorkspaces() async throws {
        let fixture = try await fixture(gitThroughHost: true)
        let child = try await workingChild(fixture)
        let result = await merge(fixture, ["delete": true], by: fixture.ownAgent)
        #expect(result.text.contains("Deleted when this turn ends."), "\(result.text)")
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: fixture.ownAgent))
        // Longer than the turn's settle: the deletion would have run by now.
        try await Task.sleep(for: turnSettle + .milliseconds(500))
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(fixture.review.finish.deferredInHost[fixture.ownAgent] != nil)

        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: child.hookSession, agentID: child.agentID))
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
    }

    @Test("Deleting its own workspace is dropped when a workspace its agent created ends in error; a notice says so")
    func ownDeleteDroppedAfterChildError() async throws {
        let fixture = try await fixture(gitThroughHost: true)
        let child = try await workingChild(fixture)
        let result = await merge(fixture, ["delete": true], by: fixture.ownAgent)
        #expect(result.text.contains("Deleted when this turn ends."), "\(result.text)")
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: fixture.ownAgent))
        fixture.disk.app.handle(
            ClaudeHookEvent(
                name: .stopFailure,
                sessionID: child.hookSession,
                agentID: child.agentID,
                error: "server_error"
            )
        )
        let own = try #require(fixture.disk.app.place(ofAgent: fixture.ownAgent)?.pane)
        #expect(await eventually { own.displayStatus == .error })
        // This Mac's host drops it and tells how it ended.
        #expect(await eventually { fixture.review.finish.deferredInHost[fixture.ownAgent] == nil })
        #expect(
            await eventually {
                fixture.review.notice
                    == .failure(
                        title: "Merged; \(fixture.workspace.name) kept",
                        detail: "Its Claude's turn ended without finishing. Delete it from Review."
                    )
            }
        )
        // Longer than the turn's settle: a deletion would have run by now.
        try await Task.sleep(for: turnSettle + .milliseconds(500))
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    @Test("Deleting its own workspace runs when a workspace its agent created hits the usage limit")
    func ownDeleteAfterChildLimit() async throws {
        let fixture = try await fixture(gitThroughHost: true)
        let app = fixture.disk.app
        let child = try await workingChild(fixture)
        let result = await merge(fixture, ["delete": true], by: fixture.ownAgent)
        #expect(result.text.contains("Deleted when this turn ends."), "\(result.text)")
        app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: fixture.ownAgent))
        let own = try #require(app.place(ofAgent: fixture.ownAgent)?.pane)
        app.handle(
            ClaudeHookEvent(
                name: .stopFailure,
                sessionID: child.hookSession,
                agentID: child.agentID,
                error: "rate_limit"
            )
        )
        #expect(await eventually { own.displayStatus.isLimit })
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
    }

    @Test(
        "Deleting its own workspace runs when a subagent's task past its deadline ends a turn a child's limit stopped"
    )
    func ownDeleteAfterChildLimitAndDeadline() async throws {
        // Nothing wakes the agent for a subagent's task: its end ends the turn at once.
        var turns = AgentTurnTimings(wakeGrace: .seconds(60))
        turns.checkInterval = .milliseconds(20)
        let fixture = try await fixture(turns: turns, gitThroughHost: true)
        let app = fixture.disk.app
        let clock = fixture.disk.clock.stop()
        let child = try await workingChild(fixture)
        let result = await merge(fixture, ["delete": true], by: fixture.ownAgent)
        #expect(result.text.contains("Deleted when this turn ends."), "\(result.text)")
        func post(_ json: String, at date: Date? = nil) throws {
            var event = try ClaudeHookEvent(json: Data(json.utf8), agentID: fixture.ownAgent)
            event.receivedAt = date
            app.handle(event)
        }
        let monitor = OwnHook.shell("m1")
        try post(OwnHook.launched("a1"))
        try post(OwnHook.subagentStart("a1"))
        try post(OwnHook.monitor(by: "a1", id: "m1", timeoutMs: 1_800_000), at: clock.date)
        try post(OwnHook.subagentStop("a1", tasks: "[\(OwnHook.subagent("a1")),\(monitor)]"))
        try post(OwnHook.wakeUp("a1"))
        try post(OwnHook.stop("[\(monitor)]"))
        let own = try #require(app.place(ofAgent: fixture.ownAgent)?.pane)
        #expect(own.statusWord == "waiting · 1 agent · 1 workspace")

        app.handle(
            ClaudeHookEvent(
                name: .stopFailure,
                sessionID: child.hookSession,
                agentID: child.agentID,
                error: "rate_limit"
            )
        )
        #expect(await eventually { own.statusWord == "waiting · 1 agent" })
        try await Task.sleep(for: turnSettle + .milliseconds(200))
        #expect(fixture.disk.exists(fixture.workspace.path))

        clock.date += 1900
        #expect(await eventually { own.displayStatus.isLimit })
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
    }

    @Test("Deleting its own workspace is dropped when a child failed while its agent waited for its subagent")
    func ownDeleteDroppedAfterChildErrorAndSubagent() async throws {
        let fixture = try await fixture(turns: AgentTurnTimings(wakeGrace: .milliseconds(50)), gitThroughHost: true)
        let app = fixture.disk.app
        let child = try await workingChild(fixture)
        app.handle(
            ClaudeHookEvent(
                name: .subagentStart,
                sessionID: workspaceSession,
                agentID: fixture.ownAgent,
                subagentID: "a1"
            )
        )
        let result = await merge(fixture, ["delete": true], by: fixture.ownAgent)
        #expect(result.text.contains("Deleted when this turn ends."), "\(result.text)")
        app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: fixture.ownAgent))
        app.handle(
            ClaudeHookEvent(
                name: .stopFailure,
                sessionID: child.hookSession,
                agentID: child.agentID,
                error: "server_error"
            )
        )
        let own = try #require(app.place(ofAgent: fixture.ownAgent)?.pane)
        #expect(await eventually { own.statusWord == "waiting · 1 agent" })
        #expect(fixture.review.finish.deferredInHost[fixture.ownAgent] != nil)

        app.handle(
            ClaudeHookEvent(
                name: .subagentStop,
                sessionID: workspaceSession,
                agentID: fixture.ownAgent,
                subagentID: "a1"
            )
        )
        #expect(await eventually { own.displayStatus == .error })
        #expect(await eventually { fixture.review.finish.deferredInHost[fixture.ownAgent] == nil })
        // Longer than the turn's settle: a deletion would have run by now.
        try await Task.sleep(for: turnSettle + .milliseconds(500))
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    @Test(
        "Deleting its own workspace waits for the agent's turn; then the row goes, and its tabs with it"
    )
    func ownDeleteAfterTurn() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let tab = try #require(project.tabs(for: fixture.workspace).first)
        let otherTab = project.tabState.addTab(in: fixture.workspace.path, kind: .shell, start: nil)
        project.tabState.activate(tab)
        _ = try #require(project.tabState.openShellOnTheRight())
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: workspaceSession, agentID: fixture.ownAgent)
        )
        let result = await merge(fixture, ["delete": true], by: fixture.ownAgent)
        #expect(!result.isError, "\(result.text)")
        #expect(
            result.text == "Merged \(fixture.workspace.name) into main: 1 commit, 1 file. Deleted when this turn ends."
        )
        #expect(read("work.txt", in: fixture.repo) == "work\n")
        #expect(fixture.disk.exists(fixture.workspace.path))
        guard case .merged(_, _, _, _, false, _, _, _, .claude, _)? = fixture.review.notice else {
            Issue.record("expected the merged notice saying when, got \(String(describing: fixture.review.notice))")
            return
        }

        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: fixture.ownAgent))
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
        let review = fixture.review
        // The deletion ends with its refresh, which takes the row away.
        #expect(await eventually { !review.isRunning })
        // This Mac's host tells the end once the folders went; the window's refresh then takes the row away.
        #expect(await eventually { !project.workspaces.contains { $0 === fixture.workspace } })
        #expect(!project.tabs.contains { $0 === tab })
        #expect(!project.tabs.contains { $0 === otherTab })
        #expect(fixture.review.notice == nil)
    }

    @Test("Deleting its own workspace waits for the agent's background subagents too: their results wake it")
    func ownDeleteAfterBackgroundAgents() async throws {
        let fixture = try await fixture()
        let agent = fixture.ownAgent
        let app = fixture.disk.app
        // As Claude Code 2.1.303 sends them: prompts without `source`, stops with `background_tasks`.
        func post(_ json: String) throws {
            app.handle(try ClaudeHookEvent(json: Data(json.utf8), agentID: agent))
        }
        let session = #""session_id":"\#(workspaceSession)","cwd":"/tmp/ws""#
        let running = #"[{"id":"a1","type":"subagent","status":"running","description":"Docs"}]"#
        try post(#"{"hook_event_name":"UserPromptSubmit",\#(session),"prompt":"merge it"}"#)
        let result = await merge(fixture, ["delete": true], by: agent)
        #expect(result.text.contains("Deleted when this turn ends."), "\(result.text)")
        try post(#"{"hook_event_name":"SubagentStart",\#(session),"agent_id":"a1","agent_type":"general-purpose"}"#)
        try post(#"{"hook_event_name":"Stop",\#(session),"stop_hook_active":false,"background_tasks":\#(running)}"#)
        // Longer than the turn's settle: the deletion would have run by now.
        try await Task.sleep(for: turnSettle + .milliseconds(500))
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(fixture.review.finish.deferredInHost[agent] != nil)

        // The subagent ends; Claude Code wakes the agent with its result, which keeps the deletion waiting.
        try post(
            #"{"hook_event_name":"SubagentStop",\#(session),"agent_id":"a1","stop_hook_active":false,"#
                + #""background_tasks":\#(running)}"#
        )
        let wakeUp = #"<task-notification>\n<task-id>a1</task-id>\n<status>completed</status>\n</task-notification>"#
        try post(#"{"hook_event_name":"UserPromptSubmit",\#(session),"prompt":"\#(wakeUp)"}"#)
        #expect(fixture.review.finish.deferredInHost[agent] != nil)
        try post(#"{"hook_event_name":"Stop",\#(session),"stop_hook_active":false,"background_tasks":[]}"#)
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
    }

    @Test("The user's prompt right after a background subagent's end keeps its own workspace: the turn ended otherwise")
    func ownDeleteDroppedByPromptAfterSubagent() async throws {
        let fixture = try await fixture()
        let agent = fixture.ownAgent
        let app = fixture.disk.app
        func post(_ json: String) throws {
            app.handle(try ClaudeHookEvent(json: Data(json.utf8), agentID: agent))
        }
        let session = #""session_id":"\#(workspaceSession)","cwd":"/tmp/ws""#
        let running = #"[{"id":"a1","type":"subagent","status":"running","description":"Docs"}]"#
        try post(#"{"hook_event_name":"UserPromptSubmit",\#(session),"prompt":"merge it"}"#)
        let result = await merge(fixture, ["delete": true], by: agent)
        #expect(result.text.contains("Deleted when this turn ends."), "\(result.text)")
        try post(#"{"hook_event_name":"SubagentStart",\#(session),"agent_id":"a1","agent_type":"general-purpose"}"#)
        try post(#"{"hook_event_name":"Stop",\#(session),"stop_hook_active":false,"background_tasks":\#(running)}"#)
        try post(#"{"hook_event_name":"SubagentStop",\#(session),"agent_id":"a1","background_tasks":\#(running)}"#)
        try post(#"{"hook_event_name":"UserPromptSubmit",\#(session),"prompt":"one more thing"}"#)
        // This Mac's host drops it and tells how it ended.
        #expect(await eventually { fixture.review.finish.deferredInHost[agent] == nil })
        try post(#"{"hook_event_name":"Stop",\#(session),"stop_hook_active":false,"background_tasks":[]}"#)
        _ = await eventually { !fixture.review.isRunning }
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    @Test("Its own workspace deferred to the turn's end stays when work appeared meanwhile, with a notice")
    func ownDeleteAfterTurnKept() async throws {
        let fixture = try await fixture()
        let result = await merge(fixture, ["delete": true], by: fixture.ownAgent)
        #expect(result.text.contains("Deleted when this turn ends."), "\(result.text)")
        try fixture.disk.write("late.txt", "late\n", in: fixture.workspace.path)
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: fixture.ownAgent))
        let review = fixture.review
        let kept = await eventually {
            if case .failure(let title, _)? = review.notice { return title.hasSuffix("kept") }
            return false
        }
        #expect(kept, "\(String(describing: review.notice))")
        guard case .failure(let title, let detail)? = review.notice else { return }
        #expect(title == "Merged; \(fixture.workspace.name) kept")
        #expect(detail.contains("late.txt"))
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(!fixture.project.tabs(for: fixture.workspace).isEmpty)
    }

    @Test("A new prompt before the turn's Stop, or right after it, keeps the workspace: a later Stop deletes nothing")
    func ownDeleteDroppedByNewTurn() async throws {
        let fixture = try await fixture()
        let agent = fixture.ownAgent
        let result = await merge(fixture, ["delete": true], by: agent)
        #expect(result.text.contains("Deleted when this turn ends."), "\(result.text)")
        // Esc, then a new prompt: that turn never sent Stop. This Mac's host drops it and tells how it ended.
        fixture.disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: workspaceSession, agentID: agent))
        _ = await eventually { fixture.review.finish.deferredInHost[agent] == nil }
        guard case .failure(let title, _)? = fixture.review.notice else {
            Issue.record("expected the kept notice, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "Merged; \(fixture.workspace.name) kept")
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: agent))
        _ = await eventually { !fixture.review.isRunning }
        #expect(fixture.disk.exists(fixture.workspace.path))

        // Merged again at once; Stop, and the user types before the deletion starts.
        try fixture.disk.write("more.txt", "more\n", in: fixture.workspace.path)
        try await fixture.disk.commitAll("more", in: fixture.workspace.path)
        await refresh(fixture.project)
        let again = await merge(fixture, ["delete": true], by: agent)
        #expect(again.text.contains("Deleted when this turn ends."), "\(again.text)")
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: agent))
        fixture.disk.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: workspaceSession, agentID: agent))
        _ = await eventually { !fixture.review.isRunning }
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(!fixture.project.tabs(for: fixture.workspace).isEmpty)
    }

    @Test("At the turn's end a tab opened since the merge, or a Review dialog about it, keeps the workspace")
    func ownDeleteKeptByNewWork() async throws {
        let fixture = try await fixture()
        let agent = fixture.ownAgent
        _ = await merge(fixture, ["delete": true], by: agent)
        let added = fixture.project.tabState.addTab(in: fixture.workspace.path, kind: .shell, start: nil)
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: agent))
        let review = fixture.review
        #expect(await eventually { review.finish.deferredInHost.isEmpty && !review.isRunning })
        guard case .failure(let title, let detail)? = review.notice else {
            Issue.record("expected the kept notice, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "Merged; \(fixture.workspace.name) kept")
        #expect(detail == "It has a tab opened since the agent asked.")
        #expect(fixture.project.tabs.contains { $0 === added })
        #expect(fixture.disk.exists(fixture.workspace.path))

        fixture.project.tabState.removeTab(added)
        try fixture.disk.write("more.txt", "more\n", in: fixture.workspace.path)
        try await fixture.disk.commitAll("more", in: fixture.workspace.path)
        await refresh(fixture.project)
        _ = await merge(fixture, ["delete": true], by: agent)
        await review.finish.beginDelete(fixture.workspace)
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: agent))
        #expect(await eventually { review.finish.deferredInHost.isEmpty && !review.isRunning })
        guard case .failure(_, let reason)? = review.notice else { return }
        #expect(reason == "It is open in Review's Delete dialog.")
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    @Test("An agent whose tab closed with its workspace gets no tools")
    func closedTabsAgentHasNoTools() async throws {
        let fixture = try await fixture()
        _ = await merge(fixture, ["delete": true], by: fixture.ownAgent)
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: workspaceSession, agentID: fixture.ownAgent))
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
        let list = await fixture.broker.call(
            tool: DrakkarMCPTools.listWorkspaces,
            arguments: [:],
            agentID: fixture.ownAgent
        )
        #expect(list.isError)
    }

    // MARK: - Conflicts

    @Test("A code conflict merges nothing: main, the workspace and their files stay as they were")
    func codeConflict() async throws {
        let fixture = try await fixture(commit: false)
        let disk = fixture.disk
        try disk.write("shared.txt", "main's\n", in: fixture.repo)
        try await disk.commitAll("main's", in: fixture.repo)
        try disk.write("shared.txt", "workspace's\n", in: fixture.workspace.path)
        try await disk.commitAll("workspace's", in: fixture.workspace.path)
        await refresh(fixture.project)
        let mainHead = try await head(fixture.repo, disk)
        let ownHead = try await head(fixture.workspace.path, disk)

        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(result.isError)
        let folder = WorkspaceEnvironment.path(of: fixture.workspace.path)
        #expect(
            result.text
                == "Not merged: \(fixture.name) can't merge cleanly into main. Nothing changed.\n"
                + "Conflicts: shared.txt (1 conflict).\n"
                + "To resolve: in \(folder), merge main into the workspace's branch, resolve the conflicts keeping the "
                + "intent of both sides, run the tests, commit, then call merge_workspace again."
        )
        #expect(try await head(fixture.repo, disk) == mainHead)
        #expect(try await head(fixture.workspace.path, disk) == ownHead)
        #expect(try await disk.git("status", "--porcelain", in: fixture.repo).isEmpty)
        #expect(read("shared.txt", in: fixture.repo) == "main's\n")
        #expect(disk.exists(fixture.workspace.path))
        #expect(fixture.review.dialog == nil)
        guard case .failure(let title, let detail)? = fixture.review.notice else {
            Issue.record("expected a notice, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "Not merged: \(fixture.workspace.name) can’t merge cleanly into main")
        #expect(detail == "Conflicts: shared.txt (1 conflict).")
    }

    @Test("An agent-file conflict merges nothing and marks the file; settled, the next call merges and carries it")
    func agentFileConflictThenMerge() async throws {
        let fixture = try await fixture(agentFiles: true, commit: false)
        let disk = fixture.disk
        let path = fixture.workspace.path
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: fixture.repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: path)
        try disk.write("work.txt", "work\n", in: path)
        try await disk.commitAll("work", in: path)
        await refresh(fixture.project)
        let mainHead = try await head(fixture.repo, disk)

        let first = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(first.isError)
        let marked = WorkspaceEnvironment.path(of: path.appending(path: Self.skill))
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
        #expect(try await head(fixture.repo, disk) == mainHead)
        #expect(read(Self.skill, in: fixture.repo) == "one\nmain's\nthree\nfour\n")
        let joined = try #require(read(Self.skill, in: path))
        #expect(joined.contains("<<<<<<<") && joined.contains("main's") && joined.contains("workspace's"))

        let unsettled = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(unsettled.isError)
        let reason = "Conflict markers are still in \(Self.skill). Settle them, then merge again."
        #expect(unsettled.text == "Not merged: \(reason)")
        #expect(fixture.review.notice == .failure(title: "\(fixture.name) not merged", detail: reason))
        #expect(try await head(fixture.repo, disk) == mainHead)

        try disk.write(Self.skill, "one\nboth\nthree\nfour\n", in: path)
        let settled = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(!settled.isError, "\(settled.text)")
        #expect(
            settled.text == "Merged \(fixture.name) into main: 1 commit, 1 file.\nCarried 1 synced file into main."
        )
        #expect(read("work.txt", in: fixture.repo) == "work\n")
        #expect(read(Self.skill, in: fixture.repo) == "one\nboth\nthree\nfour\n")
    }

    @Test("An agent file quoting a conflict marker is no conflict: only files Drakkar marked are checked")
    func quotedMarkerIsNoConflict() async throws {
        let fixture = try await fixture(agentFiles: true, commit: false)
        let path = fixture.workspace.path
        let quoted = "one\ntwo\nthree\nfour\nGit writes <<<<<<< HEAD:\n<<<<<<< HEAD\n"
        try fixture.disk.write(Self.skill, quoted, in: path)
        try fixture.disk.write("work.txt", "work\n", in: path)
        try await fixture.disk.commitAll("work", in: path)
        await refresh(fixture.project)
        let result = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.contains("Carried 1 synced file into main."))
        #expect(read(Self.skill, in: fixture.repo) == quoted)
    }

    @Test("A refresh while the merge runs leaves its synced files to the merge, which counts them in the answer")
    func refreshDuringMergeLeavesTheCarry() async throws {
        let runner = SteppingInRunner(environment: DiskWorkspaces.environment)
        let fixture = try await fixture(agentFiles: true, commit: false, runner: runner)
        let (disk, project, repo) = (fixture.disk, fixture.project, fixture.repo)
        let path = fixture.workspace.path
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: path)
        try disk.write("work.txt", "work\n", in: path)
        try await disk.commitAll("work", in: path)
        await refresh(project)
        // Right after git merged, before the host carries: the window refreshes, as when it sees main change.
        runner.stepIn(
            before: { request, arguments in
                arguments.starts(with: ["merge", "--no-ff"]) && SteppingInRunner.runs(request, in: repo)
            },
            step: { _ in
                runner.stepIn(
                    before: { request, _ in SteppingInRunner.runs(request, in: repo) },
                    step: { _ in
                        await project.refreshGit()
                        await project.agentCopies.agentFileCheckTask?.value
                    }
                )
            }
        )
        let result = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.contains("Carried 1 synced file into main."), "\(result.text)")
        #expect(read(Self.skill, in: repo) == "one\nworkspace's\nthree\nfour\n")
    }

    @Test("Merged outside Drakkar with an agent file not carried: the call marks it, and once settled only carries")
    func mergedCodeThenCarry() async throws {
        let fixture = try await fixture(agentFiles: true, commit: false)
        let disk = fixture.disk
        let path = fixture.workspace.path
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: fixture.repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: path)
        try disk.write("work.txt", "work\n", in: path)
        try await disk.commitAll("work", in: path)
        await refresh(fixture.project)
        try await disk.git("merge", "--quiet", "--no-edit", try #require(fixture.workspace.branch), in: fixture.repo)
        await refresh(fixture.project)
        #expect(fixture.workspace.isMerged)
        #expect(!fixture.workspace.agentFileConflicts.isEmpty)
        let mainHead = try await head(fixture.repo, disk)

        let first = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!first.isError, "\(first.text)")
        #expect(first.text.hasPrefix("\(fixture.workspace.name) is already merged into main."))
        #expect(
            first.text.contains(
                "Synced files not carried into main: SKILL.md not carried: main changed the same lines."
            )
        )
        #expect(first.text.hasSuffix("then call merge_workspace again to carry them."))
        #expect(disk.exists(path))
        #expect(read(Self.skill, in: path)?.contains("<<<<<<<") == true)

        try disk.write(Self.skill, "one\nboth\nthree\nfour\n", in: path)
        let second = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!second.isError, "\(second.text)")
        #expect(second.text.contains("Carried 1 synced file into main."))
        #expect(second.text.contains("Deleted \(fixture.workspace.name) with its branch."))
        #expect(read(Self.skill, in: fixture.repo) == "one\nboth\nthree\nfour\n")
        #expect(try await head(fixture.repo, disk) == mainHead)
        #expect(!disk.exists(path))
    }

    // MARK: - Refused

    @Test("A workspace without commits of its own is refused, with a notice")
    func noCommits() async throws {
        let fixture = try await fixture(commit: false)
        let result = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(result.isError)
        #expect(result.text == "Not merged: \(fixture.workspace.name) has no commits to merge.")
        try fixture.disk.write("draft.txt", "draft\n", in: fixture.workspace.path)
        await refresh(fixture.project)
        let draft = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(draft.text.hasSuffix("has uncommitted changes: draft.txt. Commit them first."))
        guard case .failure(let title, _)? = fixture.review.notice else {
            Issue.record("expected a notice, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "\(fixture.workspace.name) not merged")
    }

    @Test("A workspace being merged or removed is refused, and nothing is merged")
    func busy() async throws {
        let fixture = try await fixture()
        fixture.project.removals.finishingByUser.insert(PathKey.normalized(fixture.workspace.path))
        let result = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(result.isError)
        #expect(result.text.contains("\(fixture.workspace.name) is being merged or removed right now."))
        #expect(read("work.txt", in: fixture.repo) == nil)
    }

    @Test("A workspace merged already with nothing to carry says so")
    func alreadyMerged() async throws {
        let fixture = try await fixture()
        _ = await merge(fixture, ["workspace": .string(fixture.name)])
        await refresh(fixture.project)
        let again = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(!again.isError)
        #expect(again.text == "\(fixture.workspace.name) is already merged into main. Nothing to merge or carry.")
    }

    // MARK: - Which workspace

    @Test("An unknown workspace, main, or none from the main checkout is an error")
    func wrongWorkspace() async throws {
        let fixture = try await fixture()
        let unknown = await merge(fixture, ["workspace": "ws-99"])
        #expect(unknown.isError)
        #expect(unknown.text == "No workspace ws-99 in repo; list_workspaces shows the workspaces by name.")
        let main = await merge(fixture, ["workspace": "main"])
        #expect(main.isError)
        #expect(main.text == "main is the project's main checkout: it has nothing to merge into. Name a workspace.")
        let none = await merge(fixture, [:])
        #expect(none.isError)
        #expect(
            none.text == "`workspace` is required in the main checkout: a workspace's name as list_workspaces gives it."
        )
        let stranger = await fixture.broker.call(
            tool: DrakkarMCPTools.mergeWorkspace,
            arguments: [:],
            agentID: "no-such-pane"
        )
        #expect(stranger.isError)
        #expect(read("work.txt", in: fixture.repo) == nil)
    }

    @Test("A workspace goes by its name, not its ws-N folder or its full branch; the answer names no ws-N")
    func byNameOnly() async throws {
        let fixture = try await fixture(commit: false)
        let disk = fixture.disk
        let named = try await disk.newWorkspace(in: fixture.project, type: "feature", name: "checkout")
        try disk.write("checkout.txt", "checkout\n", in: named.path)
        try await disk.commitAll("checkout", in: named.path)
        await refresh(fixture.project)

        for wrong in [named.folderName, "feature/checkout"] {
            let refused = await merge(fixture, ["workspace": .string(wrong)])
            #expect(refused.isError)
            #expect(refused.text == "No workspace \(wrong) in repo; list_workspaces shows the workspaces by name.")
        }
        #expect(read("checkout.txt", in: fixture.repo) == nil)

        let result = await merge(fixture, ["workspace": "Checkout"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.hasPrefix("Merged checkout into main: 1 commit, 1 file."))
        #expect(!fixture.project.withoutFolders(result.text).contains("ws-"), "\(result.text)")
        #expect(read("checkout.txt", in: fixture.repo) == "checkout\n")
    }

    @Test("A name two workspaces share, renamed or on two branch types, is refused with both; nothing is merged")
    func ambiguousName() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let feature = try await disk.newWorkspace(in: project, type: "feature", name: "login")
        let fix = try await disk.newWorkspace(in: project, type: "fix", name: "login")
        for workspace in [feature, fix] {
            try disk.write(
                (workspace.branch ?? "").replacingOccurrences(of: "/", with: "-") + ".txt",
                "x\n",
                in: workspace.path
            )
            try await disk.commitAll("work", in: workspace.path)
        }
        project.tabState.rename(fixture.workspace, to: "login")
        await refresh(project)
        let mainHead = try await head(fixture.repo, disk)

        let result = await merge(fixture, ["workspace": "login", "delete": true])
        #expect(result.isError)
        let listed = [fixture.workspace, feature, fix].map {
            "login on branch \($0.branch ?? "") in \(WorkspaceEnvironment.path(of: $0.path))"
        }
        #expect(
            result.text
                == "login names 3 workspaces of repo: \(listed.joined(separator: "; ")). Drakkar's tools take a "
                + "workspace only by its name: ask the user to rename all but one in Drakkar's sidebar, then call "
                + "again."
        )
        for workspace in [fixture.workspace, feature, fix] { #expect(disk.exists(workspace.path)) }
        #expect(try await head(fixture.repo, disk) == mainHead)
        #expect(fixture.review.notice == nil)
    }

    @Test("A workspace's agent merges its own workspace, named or not, but no other")
    func permission() async throws {
        let fixture = try await fixture()
        let other = try await fixture.disk.newWorkspace(in: fixture.project)
        let otherName = fixture.project.toolName(of: other)
        let refused = await merge(fixture, ["workspace": .string(otherName)], by: fixture.ownAgent)
        #expect(refused.isError)
        #expect(
            refused.text
                == "Only the agent in the main checkout merges other workspaces; from \(fixture.name) you may merge "
                + "only \(fixture.name) itself and its child workspaces."
        )
        let fromOther = try #require(fixture.project.tabs(for: other).first?.orderedPanes.first?.agentID)
        let alsoRefused = await merge(fixture, ["workspace": .string(fixture.name)], by: fromOther)
        #expect(alsoRefused.isError)
        #expect(
            alsoRefused.text
                == "Only the agent in the main checkout merges other workspaces; from \(otherName) you may merge "
                + "only \(otherName) itself and its child workspaces."
        )
        #expect(read("work.txt", in: fixture.repo) == nil)

        let own = await merge(fixture, [:], by: fixture.ownAgent)
        #expect(!own.isError, "\(own.text)")
        #expect(own.text.hasPrefix("Merged \(fixture.workspace.name) into main"))
        #expect(read("work.txt", in: fixture.repo) == "work\n")
    }

    @Test(
        "A workspace's agent merges and deletes its child workspace at once, into its own branch; the child's tab closes"
    )
    func childWorkspace() async throws {
        let fixture = try await fixture()
        let task: JSONValue = ["task": "Do the form", "name": "form", "type": "feature"]
        let made = await fixture.broker.call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [task]],
            agentID: fixture.ownAgent
        )
        #expect(!made.isError, "\(made.text)")
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
        let child = try #require(fixture.project.children(of: fixture.workspace).first)
        try fixture.disk.write("form.txt", "form\n", in: child.path)
        try await fixture.disk.commitAll("form", in: child.path)
        await refresh(fixture.project)
        let childTab = try #require(fixture.project.tabs(for: child).first)
        let childAgent = try #require(childTab.agentPane)
        #expect(await eventually { childAgent.command != nil })
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .stop, sessionID: childAgent.hookSession, agentID: childAgent.agentID)
        )
        let childName = fixture.project.toolName(of: child)

        let result = await merge(fixture, ["workspace": .string(childName), "delete": true], by: fixture.ownAgent)
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.hasPrefix("Merged \(child.name) into \(try #require(fixture.workspace.branch))"))
        #expect(result.text.contains("Deleted \(child.name) with its branch."))
        #expect(read("form.txt", in: fixture.workspace.path) == "form\n")
        #expect(read("form.txt", in: fixture.repo) == nil)
        #expect(!fixture.disk.exists(child.path))
        #expect(!fixture.project.tabs.contains { $0 === childTab })
    }

    @Test("Merged without delete, an agent's workspace is said to go by itself; the user's is not")
    func agentWorkspaceGoesByItself() async throws {
        let fixture = try await fixture()
        let user = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(!user.isError, "\(user.text)")
        #expect(!user.text.contains("deletes it on its own"))

        let task: JSONValue = ["task": "Do the form", "name": "form", "type": "feature"]
        let made = await fixture.broker.call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [task]],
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

        let result = await merge(
            fixture,
            ["workspace": .string(fixture.project.toolName(of: child))],
            by: fixture.ownAgent
        )
        #expect(!result.isError, "\(result.text)")
        let branch = try #require(fixture.workspace.branch)
        #expect(
            result.text
                == "Merged form into \(branch): 1 commit, 1 file. Drakkar deletes it on its own once its agents stop "
                + "working; Undo for 2 minutes."
        )
    }
}

/// Hook inputs of the workspace's own agent, on its session, as Claude Code 2.1.310 writes them.
private enum OwnHook {
    private static let common =
        #""session_id":"\#(workspaceSession)","transcript_path":"/tmp/ws.jsonl","cwd":"/tmp/repo","permission_mode":"auto""#

    static func subagentStart(_ id: String) -> String {
        #"{"hook_event_name":"SubagentStart",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose"}"#
    }

    /// The `PostToolUse` of the `Agent` call that sent subagent `id` to the background.
    static func launched(_ id: String) -> String {
        #"{"hook_event_name":"PostToolUse",\#(common),"tool_name":"Agent","tool_input":{"prompt":"Fix it"},"#
            + #""tool_response":{"status":"async_launched","agentId":"\#(id)","description":"Fix it"}}"#
    }

    /// The `PostToolUse` of subagent `agent` for a `Monitor` call that follows a log as task `id` for `timeoutMs`.
    static func monitor(by agent: String, id: String, timeoutMs: Int) -> String {
        #"{"hook_event_name":"PostToolUse",\#(common),"agent_id":"\#(agent)","agent_type":"general-purpose","#
            + #""tool_name":"Monitor","tool_input":{"command":"tail -f app.log","description":"log","#
            + #""timeout_ms":\#(timeoutMs)},"tool_response":{"taskId":"\#(id)","timeoutMs":\#(timeoutMs),"#
            + #""persistent":false},"tool_use_id":"toolu_3"}"#
    }

    /// The `background_tasks` entry of running subagent `id`.
    static func subagent(_ id: String) -> String {
        #"{"id":"\#(id)","type":"subagent","status":"running","description":"Task \#(id)","agent_type":"general-purpose"}"#
    }

    /// The `background_tasks` entry of running shell `id`.
    static func shell(_ id: String) -> String {
        #"{"id":"\#(id)","type":"shell","status":"running","description":"Task \#(id)","command":"tail -f app.log"}"#
    }

    static func stop(_ tasks: String) -> String {
        #"{"hook_event_name":"Stop",\#(common),"stop_hook_active":false,"#
            + #""last_assistant_message":"Waiting.","background_tasks":\#(tasks),"session_crons":[]}"#
    }

    static func subagentStop(_ id: String, tasks: String) -> String {
        #"{"hook_event_name":"SubagentStop",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose","#
            + #""stop_hook_active":false,"agent_transcript_path":"/tmp/a.jsonl","background_tasks":\#(tasks),"#
            + #""session_crons":[]}"#
    }

    /// The prompt Claude Code wakes the agent with when background agent `id` stopped.
    static func wakeUp(_ id: String) -> String {
        let xml =
            #"<task-notification>\n<task-id>\#(id)</task-id>\n<status>completed</status>\n"#
            + #"<summary>Agent \"Task \#(id)\" is waiting on its own background work</summary>\n</task-notification>"#
        return #"{"hook_event_name":"UserPromptSubmit",\#(common),"prompt":"\#(xml)"}"#
    }
}
