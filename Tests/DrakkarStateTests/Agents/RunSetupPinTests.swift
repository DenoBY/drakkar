import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of `run_workspace_setup` to the agents of this Mac: the refusals of its arguments, of the
/// workspace it names and of a setup that must not run, in their order, a setup and a full setup that ended or still
/// run, and the setups of a workspace of several repositories.
@Suite("Run setup answers", .serialized, .hangGuard)
@MainActor
struct RunSetupPinTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let tools: DrakkarTools
        /// The pane of the agent in the main checkout.
        let agent: String

        func run(_ arguments: [String: JSONValue] = [:], agent: String? = nil) async -> MCPToolResult {
            await tools.call(
                tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
                arguments: arguments,
                agentID: agent ?? self.agent
            )
        }

        /// The pane of a shell tab opened in `folder`.
        func agent(in folder: URL) throws -> String {
            try #require(project.tabState.addTab(in: folder, kind: .shell, start: nil).orderedPanes.first).agentID
        }

        /// Has a setup that outlasts this long answer that it still runs.
        func answerWithin(_ limit: Duration) async throws {
            try await #require(disk.played.engine.withLock { $0 }).setSetupAnswerLimit(limit)
        }
    }

    private func fixture(
        repositories: [String] = ["repo"],
        folder: String = "repo",
        prepare: (DiskWorkspaces) async throws -> Void = { _ in }
    ) async throws -> Fixture {
        let disk = try await DiskWorkspaces(
            repositories: repositories,
            gitThroughHost: true,
            hostPreferences: true,
            hostRunLog: true
        )
        try await prepare(disk)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo(folder))
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        return Fixture(disk: disk, project: project, tools: DrakkarTools(app: disk.app), agent: pane.agentID)
    }

    private static func allow(_ store: ProjectStore, setup: String?, full: String? = nil) {
        store.updatePreferences { entry in
            entry.setupCommand = setup
            entry.fullSetupCommand = full
            entry.workspaceSetupAnswered = true
        }
    }

    /// Expects exactly the error `text`.
    private func refusal(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(result.isError, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    /// Expects exactly `text`, no error, with each run's start and duration as `…`.
    private func pin(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!result.isError, "\(result.text)", sourceLocation: sourceLocation)
        #expect(Self.timeless(result.text) == text, sourceLocation: sourceLocation)
    }

    /// `text` with each run's start and duration as `…`, which differ from run to run.
    private static func timeless(_ text: String) -> String {
        text.replacing(/"started":"[^"]*"/, with: #""started":"…""#)
            .replacing(/"duration_seconds":[0-9.]+/, with: #""duration_seconds":"…""#)
    }

    // MARK: - One repository

    @Test("The refusals of the arguments")
    func arguments() async throws {
        let fixture = try await fixture()
        Self.allow(fixture.project, setup: "echo ok")
        _ = try await fixture.disk.newWorkspace(in: fixture.project, type: "feature", name: "search")
        refusal(
            await fixture.run(["workspace": "search", "fast": true]),
            "`fast` is not an argument: pass workspace, or nothing for your own workspace, full and project."
        )
        refusal(
            await fixture.run(["workspace": 3]),
            "`workspace` must be a string: a workspace's name as list_workspaces gives it."
        )
        refusal(
            await fixture.run(["workspace": "search", "full": "yes"]),
            "`full` must be true or false: true runs the project's full setup."
        )
        refusal(
            await fixture.run(["workspace": "search", "project": 3]),
            "`project` must be a string: a project's name, as workspace_info lists it."
        )
        refusal(
            await fixture.run(["workspace": "search", "project": "shop"]),
            "`project` is only for a folder of several repositories; repo is one repository: leave it out."
        )
    }

    @Test("The refusals of the workspace: no listed caller, no name, main, unknown, a copy, creating, not own, two")
    func targets() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        Self.allow(project, setup: "echo ok")
        let search = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        _ = try await disk.newWorkspace(in: project, type: "fix", name: "cart")
        _ = try await disk.newWorkspace(in: project, type: "feature", name: "login")
        _ = try await disk.newWorkspace(in: project, type: "fix", name: "login")
        _ = try await disk.addClaudeCopy("helper", base: "feature/search", in: search.path)
        await project.refreshGit()
        let copy = try #require(project.agentWorktrees(of: search).first)
        let elsewhere = disk.base.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)

        refusal(
            await fixture.run(["workspace": "search"], agent: try fixture.agent(in: elsewhere)),
            "This agent runs in \(WorkspaceEnvironment.path(of: elsewhere)), which is not a workspace of repo (an "
                + "agent's copy or another worktree): it cannot run a workspace's setup."
        )
        refusal(
            await fixture.run(["workspace": "search"], agent: try fixture.agent(in: copy.path)),
            "This agent runs in \(WorkspaceEnvironment.path(of: copy.path)), which is not a workspace of repo (an "
                + "agent's copy or another worktree): it cannot run a workspace's setup."
        )
        refusal(
            await fixture.run(),
            "`workspace` is required in the main checkout: a workspace's name as list_workspaces gives it."
        )
        refusal(
            await fixture.run(["workspace": "MAIN"]),
            "main is the project's main checkout: setup runs only in workspaces. Name a workspace."
        )
        refusal(
            await fixture.run(["workspace": "ws-99"]),
            "No workspace ws-99 in repo; list_workspaces shows the workspaces by name."
        )
        refusal(
            await fixture.run(["workspace": .string(copy.folderName)]),
            "\(copy.folderName) is an agent's copy: agent copies get the copy list but never run setup."
        )
        project.creations.pending.append(PendingWorkspace(name: "ws-7", agent: .claude, title: "draft"))
        refusal(
            await fixture.run(["workspace": "Draft"]),
            "Draft is still being created; its setup runs as part of that."
        )
        project.creations.pending.removeAll()
        refusal(
            await fixture.run(["workspace": "cart"], agent: try fixture.agent(in: search.path)),
            "Only the agent in the main checkout runs the setup of other workspaces; from search you may run only "
                + "search's."
        )
        let ambiguous = await fixture.run(["workspace": "login"])
        #expect(ambiguous.isError)
        #expect(ambiguous.text.hasPrefix("login names 2 workspaces of repo: login on branch "), "\(ambiguous.text)")
        #expect(
            ambiguous.text.hasSuffix(
                ". Drakkar's tools take a workspace only by its name: ask the user to rename all but one in Drakkar's "
                    + "sidebar, then call again."
            )
        )
    }

    @Test("The refusals of a setup that must not run, in their order: creating, deleting, running, full running")
    func busyInOrder() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        Self.allow(project, setup: "echo ok", full: "echo full")
        let search = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        let key = PathKey.normalized(search.path)
        project.creations.pending.append(PendingWorkspace(name: search.folderName, agent: .claude))
        project.removals.removingWorktrees.insert(key)
        project.setups.runningFull[key] = "echo full"
        project.setups.running[key] = "echo ok"
        defer {
            project.creations.pending.removeAll()
            project.removals.removingWorktrees = []
            project.setups.runningFull = [:]
            project.setups.running = [:]
        }

        refusal(
            await fixture.run(["workspace": "search"]),
            "search is still being created; its setup runs as part of that."
        )
        project.creations.pending.removeAll()
        refusal(await fixture.run(["workspace": "search"]), "search is being deleted, so its setup does not run.")
        project.removals.removingWorktrees = []
        refusal(
            await fixture.run(["workspace": "search"]),
            "search's full setup is already running; call workspace_settings once it ends."
        )
        refusal(
            await fixture.run(["workspace": "search", "full": true]),
            "search's full setup is already running; call workspace_settings once it ends."
        )
        project.setups.runningFull = [:]
        refusal(
            await fixture.run(["workspace": "search"]),
            "search's setup or teardown is already running; call workspace_settings once it ends."
        )
        refusal(
            await fixture.run(["workspace": "search", "full": true]),
            "search's setup or teardown is already running; call workspace_settings once it ends."
        )
    }

    @Test("A setup waiting for Run this setup? is not run, nor is a full setup")
    func waitsForAnswer() async throws {
        let fixture = try await fixture { disk in
            let config = #"{"setup": "echo repo", "fullSetup": "echo full"}"#
            try disk.write(WorkspaceConfig.relativePath, config, in: disk.repo())
            try await disk.commitAll("settings", in: disk.repo())
        }
        _ = try await fixture.disk.newWorkspace(in: fixture.project, type: "feature", name: "search")
        #expect(!fixture.project.setups.approvals.isEmpty)
        let waits = "Not run: search's setup is waiting for the user's answer to Run this setup? in Drakkar."
        refusal(await fixture.run(["workspace": "search"]), waits)
        refusal(await fixture.run(["workspace": "search", "full": true]), waits)
    }

    @Test("Nothing to run; a full setup after a failed, stopped or skipped setup, by the strip and by the log")
    func nothingAndFullBlocks() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        Self.allow(project, setup: nil)
        let search = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        let path = search.path
        refusal(await fixture.run(["workspace": "search"]), "repo has no setup command, so there is nothing to run.")
        refusal(
            await fixture.run(["workspace": "search", "full": true]),
            "repo has no full setup command, so there is nothing to run."
        )

        Self.allow(project, setup: "echo ok", full: "echo full")
        let failure = SetupFailure(code: 1, date: Date(), output: "broke", agent: .claude, agentRuns: true)
        project.setups.setStatus(.failed(failure), at: path)
        refusal(
            await fixture.run(["workspace": "search", "full": true]),
            "search's setup failed, so its full setup does not run: it brings only a ready workspace to the full "
                + "one. Fix the setup first (workspace_settings shows its output)."
        )
        project.setups.setStatus(.stopped(failure), at: path)
        refusal(
            await fixture.run(["workspace": "search", "full": true]),
            "search's setup was stopped by the user, so its full setup does not run: it brings only a ready "
                + "workspace to the full one."
        )
        project.setups.setStatus(.skipped(SkippedSetup(command: "echo ok")), at: path)
        refusal(
            await fixture.run(["workspace": "search", "full": true]),
            "search's setup did not run (skipped), so its full setup does not run: it brings only a ready "
                + "workspace to the full one."
        )
        project.setups.setStatus(.setupReady(SkippedSetup(command: "echo ok")), at: path)
        refusal(
            await fixture.run(["workspace": "search", "full": true]),
            "search's setup did not run (skipped), so its full setup does not run: it brings only a ready "
                + "workspace to the full one."
        )
        project.setups.setStatus(nil, at: path)
        project.services.workspaceRuns.record(
            WorkspaceCommandRun(command: "echo ok", started: Date(), duration: 1, result: .cancelled, output: ""),
            as: .setup,
            in: PathKey.normalized(path)
        )
        refusal(
            await fixture.run(["workspace": "search", "full": true]),
            "search's setup was stopped by the user, so its full setup does not run: it brings only a ready "
                + "workspace to the full one."
        )
    }

    @Test("Commands the user did not allow: the agent's waiting for Allow, a script changed since the Allow")
    func notAllowed() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        try disk.write(".drakkar/workspace/s.sh", "echo one\n", in: disk.repo())
        Self.allow(project, setup: "echo ok")
        _ = try await disk.newWorkspace(in: project, type: "feature", name: "search")

        let saved = await fixture.tools.call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: ["setup": "sh .drakkar/workspace/s.sh"],
            agentID: fixture.agent
        )
        #expect(!saved.isError, "\(saved.text)")
        refusal(
            await fixture.run(["workspace": "search"]),
            "Not run: the commands are waiting for the user's Allow in Workspace settings: they do not run until "
                + "then. Tell the user; Drakkar runs only commands the user allowed."
        )

        let shown = try #require(project.settings.snapshot().pending)
        #expect(await project.settings.allowWorkspaceCommands(shown: shown.commands))
        try disk.write(".drakkar/workspace/s.sh", "echo two\n", in: disk.repo())
        refusal(
            await fixture.run(["workspace": "search"]),
            "Not run: the commands are not allowed as they are: .drakkar/workspace/s.sh changed since the user "
                + "allowed them; they do not run until the user's Allow in Workspace settings or Run this setup?. "
                + "Tell the user; Drakkar runs only commands the user allowed."
        )
    }

    @Test("A setup and a full setup that ended: the run, its output and the workspace")
    func ended() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        Self.allow(project, setup: "echo ok", full: "echo full")
        let search = try await disk.newWorkspace(in: project, type: "feature", name: "search")

        pin(
            await fixture.run(["workspace": "search"]),
            #"{"command":"echo ok","duration_seconds":"…","exit_status":0,"output":"ok","result":"succeeded","#
                + #""started":"…","workspace":"search"}"#
        )
        pin(
            await fixture.run(["full": true], agent: try fixture.agent(in: search.path)),
            #"{"command":"echo full","duration_seconds":"…","exit_status":0,"full_setup":true,"output":"full","#
                + #""result":"succeeded","started":"…","workspace":"search"}"#
        )
        Self.allow(project, setup: "echo broke >&2; exit 3")
        pin(
            await fixture.run(["workspace": "search"]),
            #"{"command":"echo broke >&2; exit 3","duration_seconds":"…","exit_status":3,"output":"broke","#
                + #""result":"failed with exit status 3","started":"…","workspace":"search"}"#
        )
    }

    @Test("A setup and a full setup that outlast the answer still run on the workspace's row")
    func stillRuns() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        Self.allow(project, setup: "echo ok", full: "sleep 1")
        let search = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        let key = PathKey.normalized(search.path)
        Self.allow(project, setup: "sleep 1", full: "sleep 1")
        try await fixture.answerWithin(.milliseconds(100))

        #expect(
            await fixture.run(["workspace": "search"]).text
                == "search's setup still runs after 0 s; Drakkar shows it on the workspace's row. Call "
                + "workspace_settings once it ends for its outcome and output."
        )
        #expect(await eventually { project.setups.running[key] == nil })
        #expect(
            await fixture.run(["workspace": "search", "full": true]).text
                == "search's full setup still runs after 0 s; Drakkar shows it on the workspace's row. Call "
                + "workspace_settings once it ends for its outcome and output."
        )
        #expect(await eventually { project.setups.runningFull[key] == nil })
    }

    // MARK: - A workspace of several repositories

    /// Makes the workspace `name` of `projects` of the folder through the main checkout's agent and waits until it is
    /// made and its agent's tab is open.
    private func group(_ fixture: Fixture, _ name: String, projects: [String]) async throws -> WorkspaceModel {
        let task: JSONValue = [
            "task": .string("Do \(name)"), "name": .string(name), "type": "feature",
            "projects": .array(projects.map(JSONValue.string)),
        ]
        let made = await fixture.tools.call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [task]],
            agentID: fixture.agent
        )
        #expect(!made.isError, "\(made.text)")
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
        for member in fixture.project.members { await member.refreshGit() }
        let model = try #require(fixture.project.workspaces.first { fixture.project.toolName(of: $0) == name })
        #expect(await eventually { !fixture.project.tabs(for: model).isEmpty })
        return model
    }

    private func groupFixture() async throws -> Fixture {
        let ignoreProjects = { (disk: DiskWorkspaces) in
            try disk.write(".gitignore", "api/\nweb/\ndocs/\n", in: disk.repo("shop"))
            _ = try await disk.commitAll("Ignore the projects", in: disk.repo("shop"))
        }
        let repositories = ["shop", "shop/api", "shop/web", "shop/docs"]
        let fixture = try await fixture(repositories: repositories, folder: "shop", prepare: ignoreProjects)
        for name in ["api", "web"] {
            let store = try #require(fixture.project.members.first { $0.project.name == name })
            Self.allow(store, setup: "echo \(name)", full: name == "api" ? "echo full" : nil)
        }
        Self.allow(fixture.project, setup: "touch folder-ran")
        return fixture
    }

    @Test("A workspace of several: each project's setup, one project's, its refusals, a full setup")
    func groupRuns() async throws {
        let fixture = try await groupFixture()
        let form = try await group(fixture, "form", projects: ["api", "web"])

        pin(
            await fixture.run(["workspace": "form"]),
            #"{"projects":[{"command":"echo api","duration_seconds":"…","exit_status":0,"output":"api","#
                + #""project":"api","result":"succeeded","started":"…"},{"command":"echo web","#
                + #""duration_seconds":"…","exit_status":0,"output":"web","project":"web","result":"succeeded","#
                + #""started":"…"}],"workspace":"form"}"#
        )
        pin(
            await fixture.run(["workspace": "form", "project": "WEB"]),
            #"{"projects":[{"command":"echo web","duration_seconds":"…","exit_status":0,"output":"web","#
                + #""project":"web","result":"succeeded","started":"…"}],"workspace":"form"}"#
        )
        pin(
            await fixture.run(["full": true], agent: try fixture.agent(in: form.path)),
            #"{"full_setup":true,"projects":[{"command":"echo full","duration_seconds":"…","exit_status":0,"#
                + #""output":"full","project":"api","result":"succeeded","started":"…"}],"workspace":"form"}"#
        )
        refusal(
            await fixture.run(["workspace": "form", "project": "shop"]),
            "shop is the folder itself: its worktree is form's folder, where no setup runs. Name one of form's "
                + "projects: api and web."
        )
        refusal(
            await fixture.run(["workspace": "form", "project": "shop", "full": true]),
            "shop is the folder itself: its worktree is form's folder, where no full setup runs. Name one of form's "
                + "projects: api and web."
        )
        refusal(
            await fixture.run(["workspace": "form", "project": "docs"]),
            "docs is not in form; its projects are api and web. add_workspace_project adds it."
        )
        refusal(
            await fixture.run(["workspace": "form", "project": "cart"]),
            "cart is not a project of shop: its projects are shop, api, docs and web."
        )
        refusal(
            await fixture.run(["workspace": "form", "project": "web", "full": true]),
            "web has no full setup command, so there is nothing to run."
        )
    }

    @Test("A workspace of several: busy, waiting, nothing to run in any project, a project's refusal, still runs")
    func groupRefusals() async throws {
        let fixture = try await groupFixture()
        let project = fixture.project
        let form = try await group(fixture, "form", projects: ["api", "web"])
        let key = PathKey.normalized(form.path)

        project.removals.removingWorktrees.insert(key)
        refusal(await fixture.run(["workspace": "form"]), "form is being deleted, so its setup does not run.")
        project.removals.removingWorktrees = []
        project.setups.runningFull[key] = "echo full"
        refusal(
            await fixture.run(["workspace": "form"]),
            "form's full setup is already running; call workspace_settings once it ends."
        )
        project.setups.runningFull = [:]
        project.setups.groups[key] = GroupSetupState(phase: .running, projects: ["api"], failures: [])
        refusal(
            await fixture.run(["workspace": "form"]),
            "form's setup is already running; call workspace_settings once it ends."
        )
        project.setups.groups[key] = GroupSetupState(phase: .waitingForApproval, projects: ["api"], failures: [])
        refusal(
            await fixture.run(["workspace": "form"]),
            "Not run: form's setup is waiting for the user's answer to Run this setup? in Drakkar."
        )
        project.setups.groups[key] = nil

        let web = try #require(project.members.first { $0.project.name == "web" })
        let group = try #require(project.groups.workspaceGroup(of: form))
        let webWorktree = try #require(group.member(of: web.project.root)).worktree
        web.setups.running[PathKey.normalized(webWorktree)] = "echo web"
        refusal(
            await fixture.run(["workspace": "form"]),
            "web in form's setup or teardown is already running; call workspace_settings once it ends."
        )
        web.setups.running = [:]
        refusal(
            await fixture.run(["workspace": "form", "full": true, "project": "web"]),
            "web has no full setup command, so there is nothing to run."
        )
        let api = try #require(project.members.first { $0.project.name == "api" })
        api.updatePreferences { $0.fullSetupCommand = nil }
        refusal(
            await fixture.run(["workspace": "form", "full": true]),
            "No project of form has a full setup command, so there is nothing to run."
        )

        api.updatePreferences { $0.setupCommand = "sleep 1" }
        try await fixture.answerWithin(.milliseconds(100))
        #expect(
            await fixture.run(["workspace": "form", "project": "api"]).text
                == "The setup of api in form still runs after 0 s; Drakkar shows it on the workspace's row. Call "
                + "workspace_settings once it ends for its outcome and output."
        )
        #expect(await eventually { project.setups.group(at: form.path) == nil })
    }
}
