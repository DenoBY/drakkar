import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of `list_workspaces` and `workspace_status` to the agents of this Mac: the family around the
/// caller, what each workspace's row says, its setup and full setup, whether it is merged, its agent's usage limit and
/// detail, the projects of a folder of several repositories, a workspace being created and the refusals.
@Suite("List and status answers", .serialized, .hangGuard)
@MainActor
struct WorkspaceListPinTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let tools: DrakkarTools
        /// The pane of the agent in the main checkout.
        let agent: String

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], agent: String? = nil) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent ?? self.agent)
        }

        func list(of agent: String? = nil) async -> MCPToolResult {
            await call(DrakkarMCPTools.listWorkspaces, agent: agent)
        }

        func status(_ name: String, agent: String? = nil) async -> MCPToolResult {
            await call(DrakkarMCPTools.workspaceStatus, ["workspace": .string(name)], agent: agent)
        }

        /// The pane of the first tab of `workspace`.
        func agent(in workspace: WorkspaceModel) throws -> String {
            try #require(project.tabs(for: workspace).first?.orderedPanes.first).agentID
        }

        /// Closes every tab of `workspace`.
        func closeTabs(of workspace: WorkspaceModel) {
            for tab in project.tabs(for: workspace) { project.tabState.removeTab(tab) }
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

    /// Expects exactly `text`, and no error.
    private func pin(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!result.isError, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    /// Expects exactly the error `text`.
    private func refusal(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(result.isError, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    /// How the answer writes `url`.
    private static func path(_ url: URL) -> String {
        WorkspaceEnvironment.path(of: url)
    }

    /// How the answer writes the ports of `workspace`.
    private static func ports(_ workspace: WorkspaceModel) throws -> String {
        try #require(workspace.record.ports).label
    }

    /// A JSON object as the answers write it: the keys sorted, each value given as JSON.
    private static func object(_ fields: [String: String]) -> String {
        "{" + fields.sorted { $0.key < $1.key }.map { #""\#($0.key)":\#($0.value)"# }.joined(separator: ",") + "}"
    }

    /// `value` as a JSON string.
    private static func string(_ value: String) -> String {
        BacklogToolAnswers.text(of: .string(value))
    }

    /// What the answers say of the user's workspace `workspace` named `name` on `branch`, with no commits, one shell
    /// tab and no setup, with `changes` over it: an empty value leaves its key out.
    private static func row(
        _ workspace: WorkspaceModel,
        _ name: String,
        branch: String,
        _ changes: [String: String] = [:]
    ) throws -> String {
        var fields = [
            "agent": #""not running""#, "agent_status": #""shell""#, "branch": string(branch), "commits_ahead": "0",
            "created_by": #""user""#, "merged": "false", "path": string(path(workspace.path)),
            "ports": string(try ports(workspace)),
            "setup": #""ok""#, "uncommitted_files": "0", "workspace": string(name),
        ]
        fields.merge(changes) { _, new in new }
        return object(fields.filter { !$0.value.isEmpty })
    }

    /// What `workspace_status` says of the user's workspace `search` with one shell tab, with `changes` over it.
    private static func search(_ workspace: WorkspaceModel, _ changes: [String: String] = [:]) throws -> String {
        var fields = ["diff": #""0 files, +0 -0""#, "parent": #""main""#]
        fields.merge(changes) { _, new in new }
        return try row(workspace, "search", branch: "feature/search", fields)
    }

    /// Makes the child `name` of the workspace of `agent` through the agent's tool and waits until it is made.
    private func child(_ fixture: Fixture, _ name: String, agent: String) async throws -> WorkspaceModel {
        let task: JSONValue = ["task": .string("Do \(name)"), "name": .string(name), "type": "feature"]
        let made = await fixture.call(DrakkarMCPTools.createWorkspaces, ["tasks": [task]], agent: agent)
        #expect(!made.isError, "\(made.text)")
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
        await fixture.project.refreshGit()
        return try #require(fixture.project.workspaces.first { $0.name == name })
    }

    // MARK: - The family

    @Test("A workspace's agent lists itself, its parent, its children and their siblings; main's its own")
    func relations() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let search = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        let cart = try await disk.newWorkspace(in: project, type: "fix", name: "cart")
        let agent = try fixture.agent(in: search)
        let form = try await child(fixture, "form", agent: agent)
        try disk.write("form.txt", "form\n", in: form.path)
        try await disk.commitAll("form", in: form.path)
        try disk.write("wip.txt", "wip\n", in: form.path)
        try disk.write("main.txt", "main\n", in: disk.repo())
        await project.refreshGit()
        let main = { (relation: String) in
            Self.object([
                "agent": #""not running""#, "agent_status": #""shell""#, "branch": #""main""#,
                "created_by": #""user""#, "merged": "false", "path": Self.string(Self.path(project.project.root)),
                "relation": Self.string(relation),
                "setup": #""ok""#, "uncommitted_files": "1", "workspace": #""main""#,
            ])
        }
        let searchRow = { (relation: String) in
            try Self.row(search, "search", branch: "feature/search", ["relation": Self.string(relation)])
        }
        let cartRow = try Self.row(cart, "cart", branch: "fix/cart", ["relation": #""sibling""#])
        let formRow = try Self.row(
            form,
            "form",
            branch: "feature/form",
            [
                "agent": #""working""#, "agent_status": #""starting""#, "commits_ahead": "1",
                "created_by": #""agent""#, "relation": #""child""#, "task": #""Do form""#, "uncommitted_files": "1",
            ]
        )

        pin(await fixture.list(of: agent), "[\(try searchRow("self")),\(main("parent")),\(formRow),\(cartRow)]")
        pin(
            await fixture.list(),
            "[\(main("self")),\(try searchRow("child")),"
                + "\(try Self.row(cart, "cart", branch: "fix/cart", ["relation": #""child""#]))]"
        )
    }

    @Test("An agent in an agent's copy lists the copy and the workspace it is shown under, by the copy's name")
    func callerInCopy() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let search = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        _ = try await disk.newWorkspace(in: project, type: "fix", name: "cart")
        _ = try await disk.addClaudeCopy("helper", base: "feature/search", in: search.path)
        await project.refreshGit()
        let copy = try #require(project.agentWorktrees(of: search).first)
        let pane = try #require(project.tabState.addTab(in: copy.path, kind: .shell, start: nil).orderedPanes.first)
        let copyRow = Self.object([
            "agent": #""not running""#, "agent_status": #""shell""#, "branch": #""worktree-helper""#,
            "commits_ahead": "0",
            "created_by": #""user""#, "merged": "false", "path": Self.string(Self.path(copy.path)),
            "relation": #""self""#, "setup": #""ok""#, "uncommitted_files": "0", "workspace": #""helper""#,
        ])
        let searchRow = try Self.row(search, "search", branch: "feature/search", ["relation": #""parent""#])

        pin(await fixture.list(of: pane.agentID), "[\(copyRow),\(searchRow)]")
    }

    // MARK: - What the row says

    @Test("agent_status is the row's note: shell, 2 tabs, No tab open, stopped, not started; agent from the panes")
    func notes() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        pin(await fixture.status("search"), try Self.search(workspace))

        _ = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        pin(await fixture.status("search"), try Self.search(workspace, ["agent_status": #""2 tabs""#]))

        fixture.closeTabs(of: workspace)
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["agent_status": #""No tab open · click to open""#])
        )

        workspace.markStopped(.claude)
        pin(await fixture.status("search"), try Self.search(workspace, ["agent_status": #""stopped""#]))
        workspace.markStopped(.shell)
        pin(await fixture.status("search"), try Self.search(workspace, ["agent_status": #""shell · stopped""#]))

        let tab = project.tabState.addTab(in: workspace.path, kind: .claude, start: nil)
        let pane = try #require(tab.agentPane)
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["agent": #""working""#, "agent_status": #""starting""#])
        )
        pane.launch.failure = Date()
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["agent": #""error""#, "agent_status": #""not started""#])
        )
    }

    @Test("The agent's usage limit with when it starts over, and what it does as agent_detail; list has neither")
    func agentDetail() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        fixture.closeTabs(of: workspace)
        let pane = try #require(project.tabState.addTab(in: workspace.path, kind: .claude, start: nil).agentPane)
        pane.isStarting = false
        pane.status = .working
        pane.statusDetail = "Bash"
        pin(
            await fixture.status("search"),
            try Self.search(
                workspace,
                ["agent": #""working""#, "agent_detail": #""Bash""#, "agent_status": #""working""#]
            )
        )
        let main = Self.object([
            "agent": #""not running""#, "agent_status": #""shell""#, "branch": #""main""#, "created_by": #""user""#,
            "merged": "false", "path": Self.string(Self.path(project.project.root)), "relation": #""self""#,
            "setup": #""ok""#, "uncommitted_files": "0", "workspace": #""main""#,
        ])
        let row = try Self.row(
            workspace,
            "search",
            branch: "feature/search",
            [
                "agent": #""working""#, "agent_detail": #""Bash""#, "agent_status": #""working""#,
                "relation": #""child""#,
            ]
        )
        pin(await fixture.list(), "[\(main),\(row)]")

        let resets = Date(timeIntervalSince1970: 1_790_000_000)
        pane.statusDetail = nil
        pane.status = .limit(resetsAt: resets)
        pin(
            await fixture.status("search"),
            try Self.search(
                workspace,
                [
                    "agent": #""limit""#, "agent_status": Self.string(pane.statusWord),
                    "resets_at": BacklogToolAnswers.text(of: WorkspaceToolFacts.time(resets)),
                ]
            )
        )
    }

    // MARK: - Setup

    @Test("setup: by the strip, failed with its error, running, stopped, skipped, not_run, ok once dismissed; a run")
    func setupStrip() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        let path = workspace.path
        let failure = SetupFailure(code: 1, date: Date(), output: "make\nbroke", agent: .claude, agentRuns: true)
        project.services.workspaceRuns.record(
            WorkspaceCommandRun(command: "make", started: Date(), duration: 1, result: .failed(status: 1), output: "x"),
            as: .setup,
            in: PathKey.normalized(path)
        )

        project.setups.setStatus(.failed(failure), at: path)
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["setup": #""failed""#, "setup_error": #""make\nbroke""#])
        )
        var running = failure
        running.isRunning = true
        project.setups.setStatus(.failed(running), at: path)
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["setup": #""running""#, "setup_error": #""make\nbroke""#])
        )
        project.setups.setStatus(.stopped(failure), at: path)
        pin(await fixture.status("search"), try Self.search(workspace, ["setup": #""stopped""#]))
        project.setups.setStatus(.skipped(SkippedSetup(command: "make")), at: path)
        pin(await fixture.status("search"), try Self.search(workspace, ["setup": #""skipped""#]))
        project.setups.setStatus(.setupReady(SkippedSetup(command: "make")), at: path)
        pin(await fixture.status("search"), try Self.search(workspace, ["setup": #""not_run""#]))
        project.setups.setStatus(nil, at: path)
        pin(await fixture.status("search"), try Self.search(workspace))

        project.setups.running[PathKey.normalized(path)] = "make"
        defer { project.setups.running = [:] }
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["agent_status": #""setting up · make""#, "setup": #""running""#])
        )
    }

    @Test("A setup waiting for Run this setup?: waiting_for_approval, and the row reads creating…")
    func setupWaitsForApproval() async throws {
        let fixture = try await fixture { disk in
            try disk.write(WorkspaceConfig.relativePath, #"{"setup": "echo repo"}"#, in: disk.repo())
            try await disk.commitAll("settings", in: disk.repo())
        }
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project, type: "feature", name: "search")
        #expect(!fixture.project.setups.approvals.isEmpty)
        fixture.closeTabs(of: workspace)
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["agent_status": #""creating…""#, "setup": #""waiting_for_approval""#])
        )
    }

    @Test("full_setup: running, failed and stopped by its strip")
    func fullSetup() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        let path = workspace.path
        let failure = SetupFailure(code: 2, date: Date(), output: "db", agent: .claude, agentRuns: true)

        project.setups.runningFull[PathKey.normalized(path)] = "make db"
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["agent_status": #""full setup…""#, "full_setup": #""running""#])
        )
        project.setups.runningFull = [:]
        project.setups.setStatus(.fullSetupFailed(failure), at: path)
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["agent_status": #""full setup failed""#, "full_setup": #""failed""#])
        )
        project.setups.setStatus(.fullSetupStopped(failure), at: path)
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["agent_status": #""full setup stopped""#, "full_setup": #""stopped""#])
        )
    }

    // MARK: - Merged, diff

    @Test("merged by Review's mark, and the diff of a workspace and of the main checkout")
    func mergedAndDiff() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        try disk.write("a.txt", "a\nb\n", in: workspace.path)
        try await disk.commitAll("a", in: workspace.path)
        try disk.write("shared.txt", "two\n", in: disk.repo())
        await project.refreshGit()
        pin(
            await fixture.status("search"),
            try Self.search(workspace, ["commits_ahead": "1", "diff": #""1 file, +2 -0""#])
        )
        pin(
            await fixture.status("main"),
            Self.object([
                "agent": #""not running""#, "agent_status": #""shell""#, "branch": #""main""#,
                "created_by": #""user""#, "diff": #""1 file, +1 -1""#, "merged": "false",
                "path": Self.string(Self.path(project.project.root)), "setup": #""ok""#, "uncommitted_files": "1",
                "workspace": #""main""#,
            ])
        )

        workspace.mergedTip = "abc"
        pin(
            await fixture.status("search"),
            try Self.search(
                workspace,
                [
                    "agent_status": #""shell · merged""#, "commits_ahead": "1", "diff": #""1 file, +2 -0""#,
                    "merged": "true",
                ]
            )
        )
    }

    // MARK: - Several repositories

    @Test("The main checkout of a folder of several repositories counts each project")
    func folderMain() async throws {
        let fixture = try await fixture(repositories: ["ivroshe/api", "ivroshe/web"], folder: "ivroshe")
        try fixture.disk.write("wip.txt", "wip\n", in: fixture.disk.repo("ivroshe/api"))
        for member in fixture.project.members { await member.refreshGit() }
        let projects =
            #"[{"branch":"main","project":"api","uncommitted_files":1},"#
            + #"{"branch":"main","project":"web","uncommitted_files":0}]"#
        let fields = [
            "agent": #""not running""#, "agent_status": #""shell""#, "created_by": #""user""#, "merged": "false",
            "path": Self.string(Self.path(fixture.project.project.root)), "projects": projects, "setup": #""ok""#,
            "workspace": #""main""#,
        ]
        pin(await fixture.list(), "[" + Self.object(fields.merging(["relation": #""self""#]) { $1 }) + "]")
        pin(
            await fixture.status("main"),
            Self.object(fields.merging(["diff": #""0 files, +0 -0""#]) { $1 })
        )
    }

    @Test("A workspace of several repositories: each project's branch and counts, its diff, whether it is merged")
    func folderWorkspace() async throws {
        let fixture = try await fixture(repositories: ["ivroshe/api", "ivroshe/web"], folder: "ivroshe")
        let task: JSONValue = [
            "task": "Do form", "name": "form", "type": "feature", "projects": ["api", "web"],
        ]
        let made = await fixture.call(DrakkarMCPTools.createWorkspaces, ["tasks": [task]])
        #expect(!made.isError, "\(made.text)")
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
        let model = try #require(fixture.project.workspaces.first { $0.name == "form" })
        #expect(await eventually { !fixture.project.tabs(for: model).isEmpty })
        let group = try #require(fixture.project.groups.workspaceGroup(of: model))
        let api = try #require(group.member(of: fixture.disk.repo("ivroshe/api")))
        try fixture.disk.write("a.txt", "a\n", in: api.worktree)
        try await fixture.disk.commitAll("a", in: api.worktree)
        for member in fixture.project.members { await member.refreshGit() }
        await fixture.project.refreshGit()
        let projects =
            #"[{"branch":"feature/form","commits_ahead":1,"project":"api","uncommitted_files":0},"#
            + #"{"branch":"feature/form","commits_ahead":0,"project":"web","uncommitted_files":0}]"#

        pin(
            await fixture.status("form"),
            Self.object([
                "agent": #""working""#, "agent_status": #""starting""#, "branch": #""feature/form""#,
                "created_by": #""agent""#, "diff": #""1 file, +1 -0""#, "merged": "false", "parent": #""main""#,
                "path": Self.string(Self.path(model.path)), "ports": Self.string(try Self.ports(model)),
                "projects": projects, "setup": #""ok""#, "task": #""Do form""#, "workspace": #""form""#,
            ])
        )
    }

    // MARK: - Creating, refusals

    @Test("A workspace being created: setting_up with the files copied so far")
    func creating() async throws {
        let fixture = try await fixture()
        fixture.project.creations.pending.append(
            PendingWorkspace(
                name: "ws-7",
                agent: .claude,
                progress: CopyProgress(files: 120, bytes: 4_000_000),
                title: "login",
                createdBy: .agent
            )
        )
        defer { fixture.project.creations.pending.removeAll() }
        pin(
            await fixture.status("LOGIN"),
            #"{"agent":"not running","copied_files":120,"created_by":"agent","merged":false,"setup":"running","#
                + #""status":"setting_up","workspace":"login"}"#
        )
        fixture.project.creations.pending[0].progress = nil
        pin(
            await fixture.status("login"),
            #"{"agent":"not running","created_by":"agent","merged":false,"setup":"running","status":"setting_up","#
                + #""workspace":"login"}"#
        )
    }

    @Test("No name, a name no workspace goes by, a name two share")
    func refusals() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let feature = try await disk.newWorkspace(in: project, type: "feature", name: "login")
        let fix = try await disk.newWorkspace(in: project, type: "fix", name: "login")
        refusal(
            await fixture.call(DrakkarMCPTools.workspaceStatus),
            "`workspace` is required: a workspace's name as list_workspaces gives it."
        )
        refusal(
            await fixture.status("nope"),
            "No workspace nope in repo; list_workspaces shows the workspaces by name."
        )
        refusal(
            await fixture.status("login"),
            "login names 2 workspaces of repo: login on branch feature/login in \(Self.path(feature.path)); login on "
                + "branch fix/login in \(Self.path(fix.path)). Drakkar's tools take a workspace only by its name: ask "
                + "the user to rename all but one in Drakkar's sidebar, then call again."
        )
    }
}
