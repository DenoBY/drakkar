import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Drakkar's MCP tools in a folder of several repositories: `ivroshe` without git holding `api`, `web` and
/// `docs`, its main checkout's agent making workspaces of its projects, adding to, listing and deleting them.
@Suite("Agent tools in a folder of several repositories", .serialized, .hangGuard)
@MainActor
struct GroupAgentToolsTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let broker: AgentWorkspaceBroker
        /// The pane of the main checkout's agent.
        let agent: String

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], agent: String? = nil) async -> MCPToolResult {
            await broker.call(tool: tool, arguments: arguments, agentID: agent ?? self.agent)
        }
    }

    private func rootOnDisk() async throws -> Fixture {
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"],
            hostPreferences: true,
            hostRunLog: true
        )
        try disk.write("compose.yml", "services: {}\n", in: disk.repo("ivroshe"))
        await disk.app.start(launchDirectory: nil)
        let root = await disk.open(disk.repo("ivroshe"))
        let pane = try #require(root.tabState.addTab(in: root.main.path, kind: .shell, start: nil).orderedPanes.first)
        return Fixture(disk: disk, root: root, broker: AgentWorkspaceBroker(app: disk.app), agent: pane.agentID)
    }

    private func json(_ result: MCPToolResult) throws -> JSONValue {
        let firstLine = result.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        return try JSONDecoder().decode(JSONValue.self, from: Data(firstLine.utf8))
    }

    private static func task(_ name: String, projects: [String], base: String? = nil) -> JSONValue {
        var task: [String: JSONValue] = [
            "task": .string("Do \(name)"),
            "name": .string(name),
            "type": "feature",
            "projects": .array(projects.map(JSONValue.string)),
        ]
        if let base { task["base"] = .string(base) }
        return .object(task)
    }

    /// Makes the workspace `name` of `projects` through the broker and waits until it is made.
    private func group(
        _ fixture: Fixture,
        _ name: String,
        projects: [String],
        base: String? = nil,
        agent: String? = nil
    ) async throws -> (model: WorkspaceModel, group: WorkspaceGroup) {
        let result = await fixture.call(
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [Self.task(name, projects: projects, base: base)]],
            agent: agent
        )
        #expect(!result.isError, "\(result.text)")
        let entry = try #require(try json(result).arrayValue?.first)
        #expect(entry["workspace"] == .string(name))
        #expect(entry["branch"] == .string("feature/\(name)"))
        #expect(await eventually { fixture.root.creations.pending.isEmpty })
        for member in fixture.root.members { await member.refreshGit() }
        let model = try #require(fixture.root.workspaces.first { fixture.root.toolName(of: $0) == name })
        // Listed before its projects' setups ran: its agent starts once they ended.
        #expect(await eventually { !fixture.root.tabs(for: model).isEmpty })
        let group = try #require(fixture.root.groups.workspaceGroup(of: model))
        #expect(entry["path"] == .string(WorkspaceEnvironment.path(of: group.folder)))
        return (model, group)
    }

    @Test("create_workspaces with projects makes a workspace of those projects on one branch, its agent in the folder")
    func createsGroup() async throws {
        let fixture = try await rootOnDisk()
        let (model, group) = try await group(fixture, "form", projects: ["web", "API"])
        #expect(group.members.map(\.project.lastPathComponent) == ["api", "web"])
        #expect(group.members.map(\.base) == ["main", "main"])
        #expect(group.branch == "feature/form")
        #expect(group.createdBy == .agent)
        #expect(group.task == "Do form")
        for member in group.members {
            #expect(
                try await fixture.disk.git("rev-parse", "--abbrev-ref", "HEAD", in: member.worktree) == "feature/form"
            )
        }
        #expect(!fixture.disk.exists(group.folder.appending(path: "docs")))
        #expect(model.record.createdBy == .agent)
        #expect(!fixture.root.tabs(for: model).isEmpty)
        // Its agent works in the folder's project, whose connections and automations it reaches.
        let pane = try #require(fixture.root.tabs(for: model).flatMap(\.orderedPanes).first)
        let placed = fixture.disk.app.agentRuns.agentPlacement(of: pane).workspace
        #expect(placed?.project == fixture.root.project.root.path(percentEncoded: false))

        let taken = await fixture.call(
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [Self.task("form", projects: ["docs"])]]
        )
        #expect(taken.isError)
        #expect(taken.text.contains("A workspace named form already exists in ivroshe"))
        #expect(fixture.disk.app.workspaceGroups.all.count == 1)
    }

    @Test("In a root that is a repository the root's own is in every workspace; its branch taken refuses the name")
    func createsInRepositoryRoot() async throws {
        let disk = try await DiskWorkspaces(
            repositories: ["shop", "shop/api", "shop/web"],
            hostPreferences: true,
            hostRunLog: true
        )
        try disk.write(".gitignore", "api/\nweb/\n", in: disk.repo("shop"))
        try await disk.commitAll("Ignore the projects", in: disk.repo("shop"))
        await disk.app.start(launchDirectory: nil)
        let root = await disk.open(disk.repo("shop"))
        let pane = try #require(root.tabState.addTab(in: root.main.path, kind: .shell, start: nil).orderedPanes.first)
        let fixture = Fixture(disk: disk, root: root, broker: AgentWorkspaceBroker(app: disk.app), agent: pane.agentID)
        let (_, group) = try await group(fixture, "form", projects: ["web"])
        #expect(group.members.map(\.project.lastPathComponent) == ["shop", "web"])
        #expect(try await disk.git("rev-parse", "--abbrev-ref", "HEAD", in: group.folder) == "feature/form")

        try await disk.git("branch", "feature/cart", in: disk.repo("shop"))
        let taken = await fixture.call(
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [Self.task("cart", projects: ["api"])]]
        )
        #expect(taken.isError)
        #expect(taken.text.contains("A branch named feature/cart exists already in shop"))
    }

    @Test("add_workspace_project adds a project to a workspace on its branch; a project in it already is an error")
    func addsProject() async throws {
        let fixture = try await rootOnDisk()
        let (model, _) = try await group(fixture, "form", projects: ["api"])
        let add = await fixture.call(DrakkarMCPTools.addWorkspaceProject, ["project": "web", "workspace": "form"])
        #expect(!add.isError, "\(add.text)")
        let group = try #require(fixture.root.groups.workspaceGroup(of: model))
        let web = try #require(group.member(of: fixture.disk.repo("ivroshe/web")))
        #expect(
            add.text
                == "Added web to form at \(WorkspaceEnvironment.path(of: web.worktree)), on branch feature/form from "
                + "main. Its agent may edit it now.\nIt has no setup."
        )
        #expect(try await fixture.disk.git("rev-parse", "--abbrev-ref", "HEAD", in: web.worktree) == "feature/form")

        let again = await fixture.call(DrakkarMCPTools.addWorkspaceProject, ["project": "web", "workspace": "form"])
        #expect(again.isError)
        #expect(again.text.hasPrefix("web is in form already"))
        let main = await fixture.call(DrakkarMCPTools.addWorkspaceProject, ["project": "docs"])
        #expect(main.isError)
        #expect(main.text.hasPrefix("`workspace` is required in the main checkout"))
    }

    /// Gives each project named a setup of its own that notes each run in its folder, as the user's own.
    private func setUp(_ projects: [String], _ fixture: Fixture, command: String = "echo ran >> runs.txt") throws {
        for name in projects {
            let store = try #require(fixture.root.members.first { $0.project.name == name })
            store.updatePreferences { entry in
                entry.setupCommand = command
                entry.workspaceSetupAnswered = true
            }
        }
    }

    /// The runs a project's setup noted in its worktree of `group`.
    private func runs(of project: String, in group: WorkspaceGroup, _ fixture: Fixture) throws -> [String] {
        let worktree = try #require(group.member(of: fixture.disk.repo("ivroshe/\(project)"))).worktree
        let text = (try? String(contentsOf: worktree.appending(path: "runs.txt"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    @Test("run_workspace_setup in a workspace of several runs each project's setup in its folder, never the folder's")
    func runsGroupSetup() async throws {
        let fixture = try await rootOnDisk()
        try setUp(["api", "web"], fixture)
        // The folder's own settings never run in a workspace's folder.
        fixture.root.updatePreferences { $0.setupCommand = "touch folder-ran" }
        let (model, group) = try await group(fixture, "form", projects: ["api", "web"])
        #expect(try runs(of: "api", in: group, fixture) == ["ran"])
        let tools = DrakkarTools(app: fixture.disk.app)
        let own = try #require(
            fixture.root.tabState.addTab(in: model.path, kind: .shell, start: nil).orderedPanes.first
        )

        let all = await tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: [:],
            agentID: own.agentID
        )
        #expect(!all.isError, "\(all.text)")
        let answer = try json(all)
        #expect(answer["workspace"] == "form")
        #expect(answer["projects"]?.arrayValue?.map { $0["project"] } == ["api", "web"])
        #expect(answer["projects"]?.arrayValue?.map { $0["result"] } == ["succeeded", "succeeded"])
        #expect(try runs(of: "api", in: group, fixture) == ["ran", "ran"])
        #expect(try runs(of: "web", in: group, fixture) == ["ran", "ran"])
        #expect(!fixture.disk.exists(group.folder.appending(path: "folder-ran")))
        #expect(fixture.root.setups.group(at: model.path) == nil)

        let one = await tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: ["workspace": "form", "project": "web"],
            agentID: fixture.agent
        )
        #expect(!one.isError, "\(one.text)")
        #expect(try json(one)["projects"]?.arrayValue?.map { $0["project"] } == ["web"])
        #expect(try runs(of: "api", in: group, fixture) == ["ran", "ran"])
        #expect(try runs(of: "web", in: group, fixture) == ["ran", "ran", "ran"])

        let absent = await tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: ["workspace": "form", "project": "docs"],
            agentID: fixture.agent
        )
        #expect(absent.isError)
        #expect(absent.text == "docs is not in form; its projects are api and web. add_workspace_project adds it.")
        let unknown = await tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: ["workspace": "form", "project": "shop"],
            agentID: fixture.agent
        )
        #expect(unknown.text == "shop is not a project of ivroshe: its projects are api, docs and web.")
    }

    @Test("A failed project's setup does not stop the next; the folder keeps which failed until a run passes")
    func groupSetupFailure() async throws {
        let fixture = try await rootOnDisk()
        try setUp(["web"], fixture)
        try setUp(["api"], fixture, command: "echo broken >&2; exit 3")
        let (model, group) = try await group(fixture, "form", projects: ["api", "web"])
        let tools = DrakkarTools(app: fixture.disk.app)
        // Its agent waits behind the Setup failed strip.
        #expect(fixture.root.creations.agentStage(of: model) == .setupFailed)
        #expect(fixture.root.tabState.tab(for: model)?.orderedPanes.map(\.kind) == [.shell])

        let result = await tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: ["workspace": "form"],
            agentID: fixture.agent
        )
        #expect(!result.isError, "\(result.text)")
        let projects = try #require(try json(result)["projects"]?.arrayValue)
        #expect(projects.map { $0["result"] } == ["failed with exit status 3", "succeeded"])
        #expect(projects.first?["output"] == "broken")
        #expect(try runs(of: "web", in: group, fixture) == ["ran", "ran"])
        let state = try #require(fixture.root.setups.group(at: model.path))
        #expect(state.phase == .failed)
        #expect(state.projects == ["api", "web"])
        #expect(state.failures.map(\.project) == ["api"])

        try setUp(["api"], fixture)
        let again = await tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: ["workspace": "form", "project": "api"],
            agentID: fixture.agent
        )
        #expect(!again.isError, "\(again.text)")
        #expect(fixture.root.setups.group(at: model.path) == nil)
        // The run that passed from the main checkout, as Ask claude to fix makes it, starts the waiting agent.
        #expect(fixture.root.setups.status(at: model.path) == nil)
        #expect(fixture.root.tabState.tab(for: model)?.orderedPanes.map(\.kind) == [.claude])
    }

    @Test("A full setup the agent runs in a workspace of several shows on the folder's row; Stop full setup stops it")
    func groupFullSetupStops() async throws {
        let fixture = try await rootOnDisk()
        try setUp(["api", "web"], fixture)
        let api = try #require(fixture.root.members.first { $0.project.name == "api" })
        let web = try #require(fixture.root.members.first { $0.project.name == "web" })
        // The sleep outlasts the hang guard: only a stop that ends it lets the test finish.
        api.updatePreferences { $0.fullSetupCommand = "sleep 3600" }
        web.updatePreferences { $0.fullSetupCommand = "echo full > full.txt" }
        let (model, group) = try await group(fixture, "form", projects: ["api", "web"])
        let tools = DrakkarTools(app: fixture.disk.app)
        try await #require(fixture.disk.played.engine.withLock { $0 }).setSetupAnswerLimit(.milliseconds(300))

        let result = await tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: ["workspace": "form", "full": true],
            agentID: fixture.agent
        )
        #expect(!result.isError && result.text.contains("still runs"), "\(result.text)")
        #expect(fixture.root.setups.runsFullSetup(at: model.path))
        #expect(fixture.root.rowNote(for: model) == "full setup…")
        #expect(fixture.root.setups.runsCommand(at: model.path))
        let again = await tools.call(
            tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
            arguments: ["workspace": "form", "full": true],
            agentID: fixture.agent
        )
        #expect(again.text == "form's full setup is already running; call workspace_settings once it ends.")

        await fixture.root.setups.stopSetup(at: model.path)
        #expect(!fixture.root.setups.runsFullSetup(at: model.path))
        #expect(!fixture.root.setups.runsCommand(at: model.path))
        let apiWorktree = try #require(group.member(of: fixture.disk.repo("ivroshe/api"))).worktree
        let webWorktree = try #require(group.member(of: fixture.disk.repo("ivroshe/web"))).worktree
        #expect(!api.setups.runsFullSetup(at: apiWorktree) && !web.setups.runsFullSetup(at: webWorktree))
        // web's full setup, still to run, does not.
        #expect(!fixture.disk.exists(webWorktree.appending(path: "full.txt")))
        let logged = [(api, apiWorktree), (web, webWorktree)].map { (store: ProjectStore, worktree: URL) in
            store.services.workspaceRuns.lastRuns(in: PathKey.normalized(worktree))?.fullSetup?.result
        }
        #expect(logged == [WorkspaceCommandRun.Result.cancelled, .cancelled])
    }

    @Test("add_workspace_project tells how the added project's setup went and whose setup ran before it")
    func addTellsSetup() async throws {
        let fixture = try await rootOnDisk()
        try setUp(["api", "web"], fixture)
        _ = try await group(fixture, "form", projects: ["api"])
        let add = await fixture.call(DrakkarMCPTools.addWorkspaceProject, ["project": "web", "workspace": "form"])
        #expect(!add.isError, "\(add.text)")
        let lines = add.text.split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[1] == "Its setup succeeded.")
        #expect(
            lines[2]
                == "The setup of api ran before web was in form, and Drakkar does not run it again: if one of them "
                + "connects to web, run its setup again with run_workspace_setup and its name in project."
        )
    }

    @Test("workspace_settings in the folder sums up each project: place, ports, setup, commands and last runs")
    func folderSummary() async throws {
        let fixture = try await rootOnDisk()
        try setUp(["web"], fixture)
        _ = try await group(fixture, "form", projects: ["api", "web"])
        let tools = DrakkarTools(app: fixture.disk.app)
        let result = await tools.call(
            tool: WorkspaceSettingsMCPTools.workspaceSettings,
            arguments: [:],
            agentID: fixture.agent
        )
        #expect(!result.isError, "\(result.text)")
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
        #expect(answer["folder"]?["name"] == "ivroshe")
        #expect(answer["guide"] == nil)
        let projects = try #require(answer["projects"]?.arrayValue)
        #expect(projects.map { $0["project"] } == ["api", "docs", "web"])
        #expect(projects.map { $0["place"] } == [0, 1, 2])
        #expect(projects[2]["ports"]?.stringValue?.hasPrefix("$DRAKKAR_GROUP_PORT_BASE + 20 to") == true)
        #expect(projects[0]["setup"] == .null && projects[2]["setup"] == "echo ran >> runs.txt")
        #expect(projects[2]["commands"] == "the user's own: they run without asking")
        #expect(projects[2]["workspaces"]?.arrayValue?.first?["workspace"] == "form")
        #expect(projects[2]["workspaces"]?.arrayValue?.first?["setup"]?["result"] == "succeeded")
        #expect(projects[1]["workspaces"] == [])

        let web = await tools.call(
            tool: WorkspaceSettingsMCPTools.workspaceSettings,
            arguments: ["project": "web"],
            agentID: fixture.agent
        )
        let settings = try JSONDecoder().decode(JSONValue.self, from: Data(web.text.utf8))
        #expect(settings["settings"]?["setup"] == "echo ran >> runs.txt")
        #expect(settings["workspaces"]?.arrayValue?.first?["setup"]?["result"] == "succeeded")
    }

    @Test(
        "create_workspaces answers waiting_for_setup_approval while Run this setup? asks for a project; Run starts the agent"
    )
    func waitsForSetupApproval() async throws {
        let fixture = try await rootOnDisk()
        try fixture.disk.write(
            ".drakkar/workspace/workspace.json",
            #"{"setup": "echo ran >> runs.txt"}"#,
            in: fixture.disk.repo("ivroshe/api")
        )
        let result = await fixture.call(
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [Self.task("form", projects: ["api", "web"])]]
        )
        #expect(!result.isError, "\(result.text)")
        #expect(try json(result).arrayValue?.first?["status"] == "waiting_for_setup_approval")
        #expect(await eventually { fixture.root.creations.pending.isEmpty })
        let model = try #require(fixture.root.workspaces.first { fixture.root.toolName(of: $0) == "form" })
        let group = try #require(fixture.root.groups.workspaceGroup(of: model))
        // Asked once the projects' settings files are read again.
        #expect(await eventually { fixture.root.setups.groupApproval != nil })
        #expect(try #require(fixture.root.setups.groupApproval).projects.map(\.name) == ["api"])
        #expect(fixture.root.tabs(for: model).isEmpty)
        let status = await fixture.call(DrakkarMCPTools.workspaceStatus, ["workspace": "form"])
        #expect(status.text.contains("waiting_for_approval"), "\(status.text)")

        await fixture.root.setups.approveGroupSetup(try #require(fixture.root.setups.groupApproval))
        #expect(try runs(of: "api", in: group, fixture) == ["ran"])
        #expect(!fixture.root.tabs(for: model).isEmpty)
        #expect(fixture.root.creations.agentStage(of: model) == .agentStarted)
    }

    @Test("create_workspaces names the chosen projects not set up, not the folder")
    func notSetUpByProject() async throws {
        let fixture = try await rootOnDisk()
        try setUp(["web"], fixture)
        let result = await fixture.call(
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [Self.task("form", projects: ["api", "web"])]]
        )
        #expect(!result.isError, "\(result.text)")
        let lines = result.text.split(separator: "\n").map(String.init)
        #expect(lines.contains { $0.hasPrefix("Workspaces of api aren't set up:") })
        #expect(lines.contains { $0.hasSuffix("asks you to with save_workspace_settings and project api.") })
        #expect(!lines.contains { $0.hasPrefix("Workspaces of web") || $0.hasPrefix("Workspaces of ivroshe") })
        #expect(await eventually { fixture.root.creations.pending.isEmpty })
    }

    @Test(
        "A project's aren’t set up notice in the folder's window goes once that project is set up: by the agent's save with project, or Nothing to set up"
    )
    func notSetUpNoticeGoesOnceSetUp() async throws {
        let fixture = try await rootOnDisk()
        let app = fixture.disk.app
        let created = await fixture.call(
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [Self.task("form", projects: ["api", "web"])]]
        )
        #expect(!created.isError, "\(created.text)")
        #expect(await eventually { fixture.root.creations.pending.isEmpty })
        let titles = { app.workspaceNotices.map(\.title) }
        #expect(titles() == ["Workspaces of api aren’t set up", "Workspaces of web aren’t set up"])
        #expect(app.workspaceNotices.allSatisfy { $0.windowID == app.appWindows.window(of: fixture.root)?.id })

        let saved = await DrakkarTools(app: app).call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: ["project": "api", "setup": "npm ci"],
            agentID: fixture.agent
        )
        #expect(!saved.isError, "\(saved.text)")
        #expect(titles() == ["Workspaces of web aren’t set up"])
        #expect(app.requestNotices.map(\.title) == ["shell wants to add a command · Setup of api"])

        let web = try #require(fixture.root.members.first { $0.project.name == "web" })
        web.settings.markWorkspaceSetupAnswered()
        #expect(titles().isEmpty)
    }

    @Test("A notice from the main checkout of a folder without git names the folder once")
    func folderNoticeTitle() async throws {
        let fixture = try await rootOnDisk()
        let tab = try #require(fixture.root.mainTabs.first)
        #expect(fixture.root.noticeTitle(of: tab) == "ivroshe")
        fixture.root.tabState.rename(tab, to: "Refunds")
        #expect(fixture.root.noticeTitle(of: tab) == "ivroshe · Refunds")
    }

    @Test("A workspace's agent learns its projects and the read-only rest; list_workspaces counts each project")
    func infoAndList() async throws {
        let fixture = try await rootOnDisk()
        let (model, group) = try await group(fixture, "form", projects: ["api", "web"])
        let api = try #require(group.member(of: fixture.disk.repo("ivroshe/api")))
        let web = try #require(group.member(of: fixture.disk.repo("ivroshe/web")))
        try fixture.disk.write("a.txt", "a\n", in: api.worktree)
        try await fixture.disk.commitAll("a", in: api.worktree)
        try fixture.disk.write("wip.txt", "wip\n", in: web.worktree)
        for member in fixture.root.members { await member.refreshGit() }
        let pane = try #require(
            fixture.root.tabState.addTab(in: model.path, kind: .shell, start: nil).orderedPanes.first
        )

        let apiPath = WorkspaceEnvironment.path(of: api.worktree)
        let webPath = WorkspaceEnvironment.path(of: web.worktree)
        let docs = WorkspaceEnvironment.path(of: fixture.disk.repo("ivroshe/docs"))
        let instructions = try #require(await fixture.disk.app.toolList(forAgent: pane.agentID).instructions)
        #expect(
            instructions.contains(
                "This workspace holds projects api in \(apiPath) and web in \(webPath), of a folder of several git "
                    + "repositories; the other projects are read-only here, and you read them in place: docs in "
                    + "\(docs)."
            )
        )
        #expect(
            instructions.contains(
                "Edit only files in \(apiPath), \(webPath); the main checkout, the projects left out and other "
                    + "workspaces are read-only from here."
            )
        )
        let info = try json(await fixture.call(DrakkarMCPTools.workspaceInfo, agent: pane.agentID))
        #expect(
            info["projects"] == [
                ["project": "api", "path": .string(apiPath), "base": "main", "branch": "feature/form"],
                ["project": "web", "path": .string(webPath), "base": "main", "branch": "feature/form"],
            ]
        )
        #expect(info["read_only"] == [["project": "docs", "path": .string(docs)]])

        let list = try json(await fixture.call(DrakkarMCPTools.listWorkspaces))
        let row = try #require(list.arrayValue?.first { $0["workspace"] == "form" })
        #expect(
            row["projects"] == [
                ["project": "api", "branch": "feature/form", "commits_ahead": 1, "uncommitted_files": 0],
                ["project": "web", "branch": "feature/form", "commits_ahead": 0, "uncommitted_files": 1],
            ]
        )
    }

    @Test("A child from @parent takes each project's branch in the parent; a project the parent lacks joins it first")
    func childOfGroup() async throws {
        let fixture = try await rootOnDisk()
        let (parent, _) = try await group(fixture, "form", projects: ["api"])
        let pane = try #require(
            fixture.root.tabState.addTab(in: parent.path, kind: .shell, start: nil).orderedPanes.first
        )
        let (child, group) = try await group(fixture, "form-fields", projects: ["api", "web"], agent: pane.agentID)
        #expect(group.members.map(\.base) == ["feature/form", "feature/form"])
        #expect(PathKey.normalized(try #require(group.parent)) == PathKey.normalized(parent.path))
        #expect(fixture.root.parentWorkspace(of: child) === parent)
        let parentGroup = try #require(fixture.root.groups.workspaceGroup(of: parent))
        #expect(parentGroup.members.map(\.project.lastPathComponent) == ["api", "web"])
    }

    @Test("delete_workspace deletes every project of the workspace and answers by project; work refuses it")
    func deletesGroup() async throws {
        let fixture = try await rootOnDisk()
        let (model, group) = try await group(fixture, "form", projects: ["api", "web"])
        let agent = try #require(fixture.root.tabs(for: model).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: agent.hookSession, agentID: agent.agentID))
        let web = try #require(group.member(of: fixture.disk.repo("ivroshe/web")))
        try fixture.disk.write("wip.txt", "wip\n", in: web.worktree)
        for member in fixture.root.members { await member.refreshGit() }

        let refused = await fixture.call(DrakkarMCPTools.deleteWorkspace, ["workspace": "form"])
        #expect(refused.isError)
        #expect(refused.text == "Not deleted: Uncommitted files in web: wip.txt.")
        #expect(fixture.disk.exists(group.folder))

        try FileManager.default.removeItem(at: web.worktree.appending(path: "wip.txt"))
        for member in fixture.root.members { await member.refreshGit() }
        let merge = await fixture.call(DrakkarMCPTools.mergeWorkspace, ["workspace": "form"])
        #expect(merge.isError)
        #expect(merge.text == "Not merged: No project has commits to merge.\nNo commits, left out: api, web.")

        let deleted = await fixture.call(DrakkarMCPTools.deleteWorkspace, ["workspace": "form"])
        #expect(!deleted.isError, "\(deleted.text)")
        #expect(
            deleted.text
                == "Deleted form with its branch in each of its projects, api and web; the user can undo it in "
                + "Drakkar for 2 minutes."
        )
        #expect(!fixture.disk.exists(group.folder))
        for member in group.members { #expect(!fixture.disk.exists(member.worktree)) }
        #expect(fixture.disk.app.workspaceGroups.all.isEmpty)
        #expect(fixture.root.workspaces.isEmpty)
    }

    @Test("A project whose worktree cannot go keeps the workspace with it; the answer names what went and what stays")
    func deletesGroupPartly() async throws {
        let fixture = try await rootOnDisk()
        let (model, group) = try await group(fixture, "form", projects: ["api", "web"])
        let agent = try #require(fixture.root.tabs(for: model).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: agent.hookSession, agentID: agent.agentID))
        let web = try #require(group.member(of: fixture.disk.repo("ivroshe/web")))
        let locked = web.worktree.path(percentEncoded: false)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked)
            withExtendedLifetime(fixture) {}
        }

        let deleted = await fixture.call(DrakkarMCPTools.deleteWorkspace, ["workspace": "form"])

        #expect(deleted.isError)
        #expect(deleted.text.hasPrefix("Deleted form in api only; it stays with web: "), "\(deleted.text)")
        #expect(deleted.text.hasSuffix("\nFor what went, the user can undo it in Drakkar for 2 minutes."))
        #expect(fixture.disk.exists(web.worktree))
    }

    /// Commits `file` in the worktree of `project` in `group`, and lets every store read it.
    private func commit(_ file: String, in project: String, of group: WorkspaceGroup, _ fixture: Fixture) async throws {
        let member = try #require(group.member(of: fixture.disk.repo("ivroshe/\(project)")))
        try fixture.disk.write(file, "\(file)\n", in: member.worktree)
        try await fixture.disk.commitAll("Add \(file)", in: member.worktree)
        for store in fixture.root.members { await store.refreshGit() }
    }

    @Test("merge_workspace merges each project with commits into its own branch and answers by project")
    func mergesGroup() async throws {
        let fixture = try await rootOnDisk()
        let (model, group) = try await group(fixture, "form", projects: ["api", "web"])
        let agent = try #require(fixture.root.tabs(for: model).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: agent.hookSession, agentID: agent.agentID))
        try await commit("a.txt", in: "api", of: group, fixture)
        let api = fixture.disk.repo("ivroshe/api")

        let merge = await fixture.call(DrakkarMCPTools.mergeWorkspace, ["workspace": "form", "title": "Add a"])

        #expect(!merge.isError, "\(merge.text)")
        #expect(
            merge.text
                == "Merged form, every project:\n- api → main · 1 commit\nNo commits, left out: web.\nDrakkar deletes "
                + "form on its own once its agents stop working; Undo for 2 minutes."
        )
        #expect(fixture.disk.exists(api.appending(path: "a.txt")))
        #expect(try await fixture.disk.git("log", "-1", "--format=%s", in: api) == "Merge feature/form: Add a")
    }

    @Test("A merged workspace of several repositories whose agent stopped is removed whole; Undo brings it back")
    func removesMergedChildGroup() async throws {
        let fixture = try await rootOnDisk()
        let (model, group) = try await group(fixture, "form", projects: ["api", "web"])
        let agent = try #require(fixture.root.tabs(for: model).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: agent.hookSession, agentID: agent.agentID)
        )
        try await commit("a.txt", in: "api", of: group, fixture)
        try await fixture.disk.git(
            "merge",
            "--no-ff",
            "--quiet",
            "-m",
            "merge",
            "feature/form",
            in: fixture.disk.repo("ivroshe/api")
        )
        for store in fixture.root.members { await store.refreshGit() }
        // Its agent still answers: nothing goes.
        #expect(fixture.disk.exists(group.folder))

        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: agent.hookSession, agentID: agent.agentID))

        #expect(await eventually { fixture.root.notice != nil })
        #expect(!fixture.disk.exists(group.folder))
        for member in group.members { #expect(!fixture.disk.exists(member.worktree)) }
        #expect(fixture.disk.app.workspaceGroups.all.isEmpty)
        guard case .removedMerged(let title, _, let undo) = fixture.root.notice else {
            Issue.record("expected the removal notice, got \(String(describing: fixture.root.notice))")
            return
        }
        #expect(title == "form merged into main · removed")

        await fixture.root.removals.undoMergedRemoval(undo)
        #expect(fixture.disk.exists(group.folder))
        for member in group.members { #expect(fixture.disk.exists(member.worktree)) }
        #expect(fixture.disk.app.workspaceGroups.all.map(\.id) == [group.id])

        // Merged, clean and idle as before, but the user brought it back: it stays.
        fixture.root.notice = nil
        await fixture.root.refreshGit()
        for store in fixture.root.members { await store.refreshGit() }
        try await Task.sleep(for: .seconds(1))
        #expect(fixture.root.notice == nil)
        #expect(fixture.disk.exists(group.folder))
        #expect(fixture.disk.app.workspaceGroups.all.map(\.id) == [group.id])
    }

    @Test("A workspace's agent deletes its own workspace of several repositories once its turn ends")
    func deletesOwnGroupAfterTurn() async throws {
        let fixture = try await rootOnDisk()
        let (model, group) = try await group(fixture, "form", projects: ["api"])
        let agent = try #require(fixture.root.tabs(for: model).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: agent.hookSession, agentID: agent.agentID)
        )

        let deleted = await fixture.call(DrakkarMCPTools.deleteWorkspace, agent: agent.agentID)

        #expect(!deleted.isError, "\(deleted.text)")
        #expect(deleted.text == "form is deleted with its branch in each of its projects when this turn ends.")
        #expect(fixture.disk.exists(group.folder))
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: agent.hookSession, agentID: agent.agentID))
        // The folder goes before the record, which the Delete forgets last.
        #expect(
            await eventually { !fixture.disk.exists(group.folder) && fixture.disk.app.workspaceGroups.all.isEmpty }
        )
    }

    @Test("A workspace's agent merging its own workspace of several repositories with delete deletes it after its turn")
    func mergesOwnGroupWithDelete() async throws {
        let fixture = try await rootOnDisk()
        let (model, group) = try await group(fixture, "form", projects: ["api", "web"])
        let agent = try #require(fixture.root.tabs(for: model).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        try await commit("a.txt", in: "web", of: group, fixture)
        fixture.disk.app.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: agent.hookSession, agentID: agent.agentID)
        )

        let merge = await fixture.call(DrakkarMCPTools.mergeWorkspace, ["delete": true], agent: agent.agentID)

        #expect(!merge.isError, "\(merge.text)")
        #expect(merge.text.hasSuffix("form is deleted with its branches when this turn ends."))
        #expect(fixture.disk.exists(fixture.disk.repo("ivroshe/web").appending(path: "a.txt")))
        #expect(fixture.disk.exists(group.folder))
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: agent.hookSession, agentID: agent.agentID))
        #expect(await eventually { !fixture.disk.exists(group.folder) })
    }
}
