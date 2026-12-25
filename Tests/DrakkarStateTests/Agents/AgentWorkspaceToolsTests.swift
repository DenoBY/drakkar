import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Drakkar's MCP tools on real repositories: an agent in `feature/login-redirect` makes children, lists
/// them, and Drakkar removes the ones merged back.
@Suite("Agent workspace tools", .serialized, .hangGuard)
@MainActor
struct AgentWorkspaceToolsTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let parent: WorkspaceModel
        let broker: AgentWorkspaceBroker
        /// The pane of the parent's agent.
        let agent: String
    }

    /// - Parameter hostKeeps: Keeps the preferences and the last runs on this Mac's host, which reads the names the
    ///   user gave workspaces from them, as the app does.
    /// - Returns: The parent `login-redirect` with one commit, and the pane of its agent.
    /// - Throws: When git or the workspace cannot be set up.
    private func parentOnDisk(hostKeeps: Bool = false) async throws -> Fixture {
        let disk = try await DiskWorkspaces(hostPreferences: hostKeeps, hostRunLog: hostKeeps)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "login-redirect")
        try disk.write("redirect.txt", "parent work\n", in: parent.path)
        try await disk.commitAll("parent work", in: parent.path)
        let pane = try #require(project.tabState.addTab(in: parent.path, kind: .shell, start: nil).orderedPanes.first)
        return Fixture(
            disk: disk,
            project: project,
            parent: parent,
            broker: AgentWorkspaceBroker(app: disk.app),
            agent: pane.agentID
        )
    }

    private func call(
        _ fixture: Fixture,
        _ tool: String,
        _ arguments: [String: JSONValue] = [:],
        agent: String? = nil
    ) async -> MCPToolResult {
        await fixture.broker.call(tool: tool, arguments: arguments, agentID: agent ?? fixture.agent)
    }

    private func json(_ result: MCPToolResult) throws -> JSONValue {
        let firstLine = result.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        return try JSONDecoder().decode(JSONValue.self, from: Data(firstLine.utf8))
    }

    private static func task(_ name: String, type: String = "feature", task: String? = nil) -> JSONValue {
        ["task": .string(task ?? "Do \(name)"), "name": .string(name), "type": .string(type)]
    }

    /// Makes one child `form` through the broker and returns it.
    private func child(_ fixture: Fixture, name: String = "form") async throws -> WorkspaceModel {
        let result = await call(fixture, DrakkarMCPTools.createWorkspaces, ["tasks": [Self.task(name)]])
        #expect(!result.isError, "\(result.text)")
        let path = try #require(try json(result).arrayValue?.first?["path"]?.stringValue)
        await created(fixture)
        return try #require(fixture.project.workspaces.first { WorkspaceEnvironment.path(of: $0.path) == path })
    }

    /// Waits until the creations the tool answered for before their copy and setup ended are done.
    private func created(_ fixture: Fixture) async {
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
    }

    /// Commits in `child` and merges its branch into the parent with git, as the parent's agent does.
    private func commitAndMerge(_ child: WorkspaceModel, into fixture: Fixture) async throws {
        let disk = fixture.disk
        try disk.write("form.txt", "form\n", in: child.path)
        try await disk.commitAll("form", in: child.path)
        try await disk.git(
            "merge",
            "--no-ff",
            "--quiet",
            "-m",
            "merge",
            try #require(child.branch),
            in: fixture.parent.path
        )
    }

    private func stopAgent(of child: WorkspaceModel, in fixture: Fixture) async throws {
        let pane = try #require(fixture.project.tabs(for: child).first?.agentPane)
        #expect(await eventually { pane.command != nil })
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
    }

    // MARK: - create_workspaces

    @Test("create_workspaces makes the children and answers per task by the name asked for, never a ws-N")
    func create() async throws {
        let fixture = try await parentOnDisk()
        let result = await call(
            fixture,
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [Self.task("login-form"), Self.task("token-refresh", type: "fix")]]
        )
        #expect(!result.isError)
        #expect(!result.text.contains("uncommitted"))
        let entries = try #require(try json(result).arrayValue)
        #expect(entries.map { $0["branch"] } == ["feature/login-form", "fix/token-refresh"])
        #expect(entries.map { $0["workspace"] } == ["login-form", "token-refresh"])
        #expect(entries.allSatisfy { $0["name"] == nil })
        // The answer comes once the worktrees are added; copying may still go on.
        #expect(entries.allSatisfy { ["created", "setting_up"].contains($0["status"]) })
        await created(fixture)
        let children = fixture.project.children(of: fixture.parent)
        #expect(Set(children.map(\.name)) == ["login-form", "token-refresh"])
        #expect(children.allSatisfy { $0.folderName.hasPrefix("ws-") })
        #expect(!fixture.project.withoutFolders(result.text).contains("ws-"), "\(result.text)")
    }

    @Test("create_workspaces refuses a taken name with why and makes nothing for it; the call's other tasks are made")
    func takenNames() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project) = (fixture.disk, fixture.project)
        try await disk.git("branch", "fix/token-refresh", in: disk.repo())
        let renamed = try await disk.newWorkspace(in: project)
        project.tabState.rename(renamed, to: "Billing")
        let branchesBefore = try await disk.git("branch", "--list", in: disk.repo())
        let result = await call(
            fixture,
            DrakkarMCPTools.createWorkspaces,
            [
                "tasks": [
                    Self.task("login-redirect", type: "fix"), Self.task("billing"), Self.task("main"),
                    Self.task("ws-7"), Self.task("token-refresh", type: "fix"), Self.task("form"),
                    Self.task("form", type: "fix"), Self.task("sidebar"),
                ]
            ]
        )
        #expect(!result.isError, "\(result.text)")
        let entries = try #require(try json(result).arrayValue)
        let made: Set<JSONValue> = ["created", "setting_up"]
        #expect(
            entries.map { $0["status"].map(made.contains) } == [false, false, false, false, false, true, false, true]
        )
        #expect(
            entries.map { $0["error"]?.stringValue } == [
                "A workspace named login-redirect already exists in repo, and Drakkar's tools tell workspaces apart "
                    + "by name. Pick another name.",
                "A workspace named billing already exists in repo, and Drakkar's tools tell workspaces apart by "
                    + "name. Pick another name.",
                "main is the main checkout's name in Drakkar's tools. Pick another name.",
                "ws-7 is the kind of name Drakkar gives a workspace made without one. Pick a name that says what the "
                    + "task is.",
                "A branch named fix/token-refresh exists already in repo. Pick another name.",
                nil,
                "form is asked for twice in this call; each workspace needs its own name.",
                nil,
            ]
        )
        #expect(entries.filter { $0["status"] == "failed" }.allSatisfy { $0["workspace"] == nil })
        await created(fixture)
        #expect(Set(project.children(of: fixture.parent).map(\.name)) == ["form", "sidebar"])
        let branches = try await disk.git("branch", "--list", in: disk.repo())
        #expect(branches.split(separator: "\n").count == branchesBefore.split(separator: "\n").count + 2)
        #expect(!branches.contains("fix/login-redirect") && !branches.contains("feature/main"))
        #expect(!branches.contains("ws-7") && !branches.contains("fix/form"))
        #expect(project.workspaces.count == 4)
    }

    @Test("A create_workspaces whose every name is taken is an error result and makes nothing")
    func allNamesTaken() async throws {
        let fixture = try await parentOnDisk()
        let result = await call(
            fixture,
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [Self.task("login-redirect", type: "fix"), Self.task("main")]]
        )
        #expect(result.isError)
        #expect(try json(result).arrayValue?.allSatisfy { $0["status"] == "failed" } == true)
        await created(fixture)
        #expect(fixture.project.workspaces.count == 1)
    }

    @Test("The same create_workspaces again, as after a dropped connection, gets the same children")
    func retry() async throws {
        let fixture = try await parentOnDisk()
        let tasks: [String: JSONValue] = ["tasks": [Self.task("login-form"), Self.task("token-refresh", type: "fix")]]
        let first = await call(fixture, DrakkarMCPTools.createWorkspaces, tasks)
        let again = await call(fixture, DrakkarMCPTools.createWorkspaces, tasks)
        await created(fixture)
        let third = await call(fixture, DrakkarMCPTools.createWorkspaces, tasks)
        let ids = { (result: MCPToolResult) in try self.json(result).arrayValue?.map { $0["workspace"] } }
        #expect(try ids(again) == ids(first))
        #expect(try ids(third) == ids(first))
        #expect(try json(third).arrayValue?.allSatisfy { $0["status"] == "created" } == true)
        #expect(fixture.project.children(of: fixture.parent).count == 2)
        // Another agent asking the same is no retry: its names are taken.
        let other = try #require(
            fixture.project.tabState.addTab(in: fixture.parent.path, kind: .shell, start: nil).orderedPanes.first
        )
        let refused = await call(fixture, DrakkarMCPTools.createWorkspaces, tasks, agent: other.agentID)
        #expect(refused.isError)
        #expect(try json(refused).arrayValue?.allSatisfy { $0["status"] == "failed" } == true)
        await created(fixture)
        #expect(fixture.project.children(of: fixture.parent).count == 2)
    }

    @Test("create_workspaces in a project never set up makes the children, says what they miss, and notices once")
    func notSetUp() async throws {
        let fixture = try await parentOnDisk(hostKeeps: true)
        let repo = fixture.disk.repo()
        try fixture.disk.write(".gitignore", "vendor/\n", in: repo)
        try fixture.disk.write("vendor/lib.php", "<?php\n", in: repo)
        let app = fixture.disk.app
        let first = await call(fixture, DrakkarMCPTools.createWorkspaces, ["tasks": [Self.task("login-form")]])
        #expect(!first.isError)
        let note = try #require(first.text.split(separator: "\n").last.map(String.init))
        let notSetUp =
            "Workspaces of repo aren't set up: they get only the branch and synced files; not copied: vendor ("
        #expect(note.hasPrefix(notSetUp))
        let name = try #require(try json(first).arrayValue?.first?["workspace"]?.stringValue)
        await created(fixture)
        #expect(fixture.project.children(of: fixture.parent).count == 1)
        let notice = try #require(app.workspaceNotices.first)
        #expect(app.workspaceNotices.count == 1)
        #expect(notice.title == "Workspaces of repo aren’t set up")
        #expect(name == "login-form")
        #expect(notice.detail == "\(name) was made without setup.")
        guard case .notSetUp(let notCopied) = notice.kind else {
            Issue.record("expected the not set up notice")
            return
        }
        #expect(notCopied.map(\.name) == ["vendor"])

        // Closed with ×: the next call still says so, but no notice comes back.
        app.dismissWorkspaceNotice(id: notice.id)
        let second = await call(fixture, DrakkarMCPTools.createWorkspaces, ["tasks": [Self.task("token-refresh")]])
        #expect(second.text.contains("aren't set up"))
        #expect(app.workspaceNotices.isEmpty)
        await created(fixture)

        fixture.project.settings.markWorkspaceSetupAnswered()
        let third = await call(fixture, DrakkarMCPTools.createWorkspaces, ["tasks": [Self.task("sidebar")]])
        #expect(!third.isError)
        #expect(!third.text.contains("aren't set up"))
        await created(fixture)
        #expect(fixture.project.children(of: fixture.parent).count == 3)
    }

    @Test("A create_workspaces that made nothing is not kept: the same call again tries again")
    func failedCallIsRetried() async throws {
        let fixture = try await parentOnDisk()
        let task: JSONValue = ["task": "Do form", "name": "form", "type": "feature", "base": "later-base"]
        let tasks: [String: JSONValue] = ["tasks": [task]]
        let failed = await call(fixture, DrakkarMCPTools.createWorkspaces, tasks)
        #expect(failed.isError)
        await created(fixture)

        try await fixture.disk.git("branch", "later-base", in: fixture.disk.repo())
        let again = await call(fixture, DrakkarMCPTools.createWorkspaces, tasks)
        #expect(!again.isError, "\(again.text)")
        await created(fixture)
        #expect(fixture.project.children(of: fixture.parent).count == 1)
    }

    @Test("base main with no branch main starts from the main folder's branch, as before @main")
    func plainMainMeansMainFolder() async throws {
        let fixture = try await parentOnDisk()
        try await fixture.disk.git("branch", "-m", "main", "trunk", in: fixture.disk.repo())
        await fixture.project.refreshGit()
        let task: JSONValue = ["task": "Do form", "name": "form", "type": "feature", "base": "main"]
        let result = await call(fixture, DrakkarMCPTools.createWorkspaces, ["tasks": [task]])
        #expect(!result.isError, "\(result.text)")
        await created(fixture)
        let child = try #require(fixture.project.children(of: fixture.parent).first)
        #expect(try await fixture.disk.git("merge-base", "--is-ancestor", "trunk", "HEAD", in: child.path) == "")
        #expect(fixture.disk.exists(child.path.appending(path: "redirect.txt")) == false)
    }

    @Test("The same create_workspaces after its child was removed says removed, not created")
    func repeatedCallAfterRemoval() async throws {
        let fixture = try await parentOnDisk()
        let tasks: [String: JSONValue] = ["tasks": [Self.task("form")]]
        _ = await call(fixture, DrakkarMCPTools.createWorkspaces, tasks)
        await created(fixture)
        let child = try #require(fixture.project.children(of: fixture.parent).first)
        try await commitAndMerge(child, into: fixture)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { !fixture.project.workspaces.contains { $0 === child } })

        let again = await call(fixture, DrakkarMCPTools.createWorkspaces, tasks)
        #expect(try json(again).arrayValue?.first?["status"] == "removed")
        #expect(fixture.project.children(of: fixture.parent).isEmpty)
    }

    @Test("Uncommitted changes in the parent add a line naming them and the commit the children start from")
    func uncommittedParent() async throws {
        let fixture = try await parentOnDisk(hostKeeps: true)
        // Set up, so no line about it follows.
        fixture.project.settings.markWorkspaceSetupAnswered()
        try fixture.disk.write("a.txt", "a\n", in: fixture.parent.path)
        try fixture.disk.write("redirect.txt", "changed\n", in: fixture.parent.path)
        let head = try await fixture.disk.git("rev-parse", "--short=7", "HEAD", in: fixture.parent.path)
        let result = await call(fixture, DrakkarMCPTools.createWorkspaces, ["tasks": [Self.task("form")]])
        #expect(!result.isError)
        let lines = result.text.split(separator: "\n")
        // The line explaining `setting_up` comes in between while the copy goes on.
        #expect(lines.count == (result.text.contains("\"setting_up\"") ? 4 : 3))
        #expect(lines.contains { $0 == WorkspaceCreationWords.reportsNote })
        await created(fixture)
        #expect(
            lines.last
                == "login-redirect had uncommitted changes in 2 files (redirect.txt, a.txt); new workspaces start from commit \(head) and don't include them."
        )
    }

    @Test("Bad arguments, the Settings switch and an unknown pane give error results")
    func errors() async throws {
        let fixture = try await parentOnDisk()
        let missing = await call(fixture, DrakkarMCPTools.createWorkspaces, ["tasks": [["name": "x"]]])
        #expect(missing.isError)
        #expect(missing.text.contains("tasks[0].task"))
        #expect(await call(fixture, DrakkarMCPTools.createWorkspaces, [:]).isError)
        #expect(await call(fixture, DrakkarMCPTools.listWorkspaces, agent: "stranger").isError)

        var settings = fixture.disk.app.settings
        settings.agentsCanCreateWorkspaces = false
        await fixture.disk.app.appSettings.save(settings)
        let off = await call(fixture, DrakkarMCPTools.createWorkspaces, ["tasks": [Self.task("form")]])
        #expect(off.isError)
        #expect(off.text == "Creating workspaces is turned off in Drakkar Settings.")
        #expect(fixture.project.workspaces.count == 1)
    }

    // MARK: - A folder of several repositories

    @Test("In a single repository projects and add_workspace_project are refused")
    func projectsOnlyInSeveral() async throws {
        let fixture = try await parentOnDisk()
        let task: JSONValue = ["task": "x", "name": "form", "type": "feature", "projects": ["repo"]]
        let create = await call(fixture, DrakkarMCPTools.createWorkspaces, ["tasks": [task]])
        #expect(create.isError)
        #expect(create.text.hasPrefix("tasks[0].projects is only for a project of several repositories"))
        let add = await call(fixture, DrakkarMCPTools.addWorkspaceProject, ["project": "repo"])
        #expect(add.isError)
        #expect(
            add.text == "add_workspace_project is only for a project of several repositories; repo is one repository."
        )
        #expect(fixture.project.workspaces.count == 1)
    }

    @Test("In a folder of several repositories main's agent learns its projects; a task must name them")
    func folderOfSeveral() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/web", "ivroshe/api"])
        let root = disk.repo("ivroshe")
        try disk.write("README.md", "x\n", in: root)
        let project = await disk.open(root)
        try disk.write("wip.txt", "wip\n", in: disk.repo("ivroshe/web"))
        await project.members[1].refreshGit()
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let broker = AgentWorkspaceBroker(app: disk.app)
        func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> MCPToolResult {
            await broker.call(tool: tool, arguments: arguments, agentID: pane.agentID)
        }
        let api = WorkspaceEnvironment.path(of: disk.repo("ivroshe/api"))
        let web = WorkspaceEnvironment.path(of: disk.repo("ivroshe/web"))

        let instructions = try #require(await disk.app.toolList(forAgent: pane.agentID).instructions)
        #expect(
            instructions.contains(
                "This project is a folder of several git repositories, a project each: api in \(api) and web in \(web)."
            )
        )
        let info = try json(await call(DrakkarMCPTools.workspaceInfo))
        #expect(
            info["projects"] == [
                ["project": "api", "path": .string(api), "branch": "main"],
                ["project": "web", "path": .string(web), "branch": "main"],
            ]
        )
        let list = try json(await call(DrakkarMCPTools.listWorkspaces))
        #expect(
            list.arrayValue?.first?["projects"] == [
                ["project": "api", "branch": "main", "uncommitted_files": 0],
                ["project": "web", "branch": "main", "uncommitted_files": 1],
            ]
        )

        let missing = await call(DrakkarMCPTools.createWorkspaces, ["tasks": [Self.task("form")]])
        #expect(missing.isError)
        #expect(missing.text.hasPrefix("tasks[0].projects is required"))
        #expect(missing.text.hasSuffix("of api and web."))
        let unknown = await call(DrakkarMCPTools.addWorkspaceProject, ["project": "docs"])
        #expect(unknown.text == "`project` names docs, which is no project here; the projects are api and web.")
        let add = await call(DrakkarMCPTools.addWorkspaceProject, ["project": "API", "workspace": "form"])
        #expect(add.text == "No workspace form in ivroshe; list_workspaces shows the workspaces by name.")
        #expect(project.workspaces.isEmpty)
    }

    // MARK: - list, status, instructions

    @Test("list_workspaces and workspace_status report the family from the models")
    func listAndStatus() async throws {
        let fixture = try await parentOnDisk()
        let child = try await child(fixture)
        try fixture.disk.write("form.txt", "form\n", in: child.path)
        try await fixture.disk.commitAll("form", in: child.path)
        try fixture.disk.write("wip.txt", "wip\n", in: child.path)
        await fixture.project.refreshGit()

        let listed = await call(fixture, DrakkarMCPTools.listWorkspaces)
        let list = try #require(try json(listed).arrayValue)
        #expect(list.map { $0["relation"] } == ["self", "parent", "child"])
        #expect(list.map { $0["workspace"] } == ["login-redirect", "main", "form"])
        #expect(list.allSatisfy { $0["name"] == nil })
        #expect(!fixture.project.withoutFolders(listed.text).contains("ws-"), "\(listed.text)")
        let entry = list[2]
        #expect(entry["branch"] == "feature/form")
        #expect(entry["task"] == "Do form")
        #expect(entry["created_by"] == "agent")
        #expect(entry["agent"] == "working")
        #expect(entry["commits_ahead"] == 1)
        #expect(entry["uncommitted_files"] == 1)
        #expect(entry["setup"] == "ok")
        #expect(entry["merged"] == false)

        let statusResult = await call(fixture, DrakkarMCPTools.workspaceStatus, ["workspace": "form"])
        let status = try json(statusResult)
        #expect(status["workspace"] == "form")
        #expect(status["diff"] == "1 file, +1 -0")
        #expect(status["agent_status"] == "starting")
        #expect(status["parent"] == "login-redirect")
        #expect(!fixture.project.withoutFolders(statusResult.text).contains("ws-"), "\(statusResult.text)")
        #expect(await call(fixture, DrakkarMCPTools.workspaceStatus, ["workspace": "nope"]).isError)

        let instructions = try #require(await fixture.disk.app.toolList(forAgent: fixture.agent).instructions)
        #expect(instructions.contains("in workspace login-redirect of project repo on branch feature/login-redirect"))
        #expect(instructions.contains("Its parent is the main checkout (main) on branch main; merges go there."))
        #expect(
            instructions.contains(
                "Drakkar carries the synced files (such as .claude/ and CLAUDE.md) back into the parent when the "
                    + "workspace is merged: do not copy them over by hand or ask the user to."
            )
        )
        #expect(!fixture.project.withoutFolders(instructions).contains("ws-"), "\(instructions)")
        #expect(
            instructions.contains(
                "Create workspaces only when the user asks to split work or hand it off. Then end your turn: Drakkar "
                    + "wakes you with each workspace agent's final message, and again if the user continues one later."
            )
        )
        #expect(!instructions.contains("Connections of this project"), "no connections, no section")
        #expect(!instructions.contains(WorkspaceToolInstructions.reportLine), "the user made this workspace")
    }

    @Test("A child's instructions and workspace_info name it and its parent by name, never by a ws-N")
    func childKnowsNames() async throws {
        let fixture = try await parentOnDisk()
        let child = try await child(fixture)
        let agent = try #require(fixture.project.tabs(for: child).first?.agentPane?.agentID)

        let instructions = try #require(await fixture.disk.app.toolList(forAgent: agent).instructions)
        #expect(instructions.contains("in workspace form of project repo on branch feature/form"))
        #expect(
            instructions.contains(
                "Its parent is workspace login-redirect on branch feature/login-redirect; merges go there."
            )
        )
        #expect(instructions.contains(WorkspaceToolInstructions.reportLine))
        #expect(!fixture.project.withoutFolders(instructions).contains("ws-"), "\(instructions)")

        let result = await call(fixture, DrakkarMCPTools.workspaceInfo, agent: agent)
        let info = try json(result)
        #expect(info["workspace"] == "form")
        #expect(info["parent"] == "login-redirect")
        #expect(info["workspace_key"]?.stringValue?.hasPrefix("ws_") == true)
        #expect(!fixture.project.withoutFolders(result.text).contains("ws-"), "\(result.text)")
    }

    @Test("workspace_status takes a workspace by its name in any case, not by its ws-N folder or its full branch")
    func statusByNameOnly() async throws {
        let fixture = try await parentOnDisk()
        let child = try await child(fixture)
        let status = { (name: String) in
            await self.call(fixture, DrakkarMCPTools.workspaceStatus, ["workspace": .string(name)])
        }
        #expect(try json(await status("FORM"))["workspace"] == "form")
        #expect(try json(await status("main"))["workspace"] == "main")

        let byFolder = await status(child.folderName)
        #expect(byFolder.isError)
        #expect(
            byFolder.text == "No workspace \(child.folderName) in repo; list_workspaces shows the workspaces by name."
        )
        let byBranch = await status("feature/form")
        #expect(byBranch.isError)
        #expect(byBranch.text.hasPrefix("No workspace feature/form in repo"))
    }

    @Test("Two workspaces of one name, renamed or on two branch types: workspace_status refuses, naming each")
    func statusOfAmbiguousName() async throws {
        let fixture = try await parentOnDisk(hostKeeps: true)
        let (disk, project) = (fixture.disk, fixture.project)
        let feature = try await disk.newWorkspace(in: project, type: "feature", name: "login")
        let fix = try await disk.newWorkspace(in: project, type: "fix", name: "login")
        let renamed = try await disk.newWorkspace(in: project)
        project.tabState.rename(renamed, to: "Login-Redirect")

        let result = await call(fixture, DrakkarMCPTools.workspaceStatus, ["workspace": "login"])
        #expect(result.isError)
        let listed = [feature, fix].map {
            "login on branch \($0.branch ?? "") in \(WorkspaceEnvironment.path(of: $0.path))"
        }
        #expect(
            result.text
                == "login names 2 workspaces of repo: \(listed.joined(separator: "; ")). Drakkar's tools take a "
                + "workspace only by its name: ask the user to rename all but one in Drakkar's sidebar, then call again."
        )

        let renamedToo = await call(fixture, DrakkarMCPTools.workspaceStatus, ["workspace": "login-redirect"])
        #expect(renamedToo.isError)
        #expect(renamedToo.text.hasPrefix("login-redirect names 2 workspaces of repo: login-redirect on branch "))
        #expect(renamedToo.text.contains("Login-Redirect on branch \(renamed.branch ?? "")"))
    }

    @Test("merge_workspace refuses a child whose parent is on a detached HEAD instead of merging it into main")
    func mergeRefusedWhileParentDetached() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project) = (fixture.disk, fixture.project)
        let child = try await child(fixture)
        try disk.write("form.txt", "form\n", in: child.path)
        try await disk.commitAll("form", in: child.path)
        try await disk.git("checkout", "--quiet", "--detach", in: fixture.parent.path)
        await project.refreshGit()
        #expect(project.mergeParent(of: child) === fixture.parent)
        #expect(!project.mergeTarget(of: child).isParent)

        let pane = try #require(project.tabs(for: child).first?.agentPane)
        try await stopAgent(of: child, in: fixture)
        for agent in [pane.agentID, fixture.agent] {
            let result = await call(fixture, DrakkarMCPTools.mergeWorkspace, ["workspace": "form"], agent: agent)
            #expect(result.isError)
            #expect(
                result.text
                    == "Not merged: form's parent workspace has no branch checked out, so the merge would go into "
                    + "main instead. Try again once the parent is back on its branch."
            )
        }
        #expect(!disk.exists(disk.repo().appending(path: "form.txt")))
    }

    @Test("Another's child and the workspace a subagent's copy is in are not the caller's to merge or delete")
    func changeRefusedOutsideOwn() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project) = (fixture.disk, fixture.project)
        let child = try await child(fixture)
        let childAgent = try #require(project.tabs(for: child).first?.agentPane).agentID
        let other = try await disk.newWorkspace(in: project)
        let otherName = project.toolName(of: other)
        let otherAgent = try #require(
            project.tabState.addTab(in: other.path, kind: .shell, start: nil).orderedPanes.first
        )
        let branch = try #require(fixture.parent.branch)
        let copy = try await disk.addClaudeCopy("agent-a1", base: branch, in: fixture.parent.path)
        try disk.write("draft.txt", "draft\n", in: copy)
        await project.refreshGit()
        let copyModel = try #require(project.copies.first { PathKey.normalized($0.path) == PathKey.normalized(copy) })
        let copyAgent = try #require(
            project.tabState.addTab(in: copyModel.path, kind: .shell, start: nil).orderedPanes.first
        )

        for (tool, verbs, verb) in [
            (DrakkarMCPTools.mergeWorkspace, "merges", "merge"), (DrakkarMCPTools.deleteWorkspace, "deletes", "delete"),
        ] {
            let notYours = { (own: String) in
                "Only the agent in the main checkout \(verbs) other workspaces; from \(own) you may \(verb) only "
                    + "\(own) itself and its child workspaces."
            }
            let othersChild = await call(fixture, tool, ["workspace": "form"], agent: otherAgent.agentID)
            #expect(othersChild.isError)
            #expect(othersChild.text == notYours(otherName))
            let parent = await call(fixture, tool, ["workspace": "login-redirect"], agent: childAgent)
            #expect(parent.isError)
            #expect(parent.text == notYours("form"))
            let fromCopy = await call(fixture, tool, ["workspace": "login-redirect"], agent: copyAgent.agentID)
            #expect(fromCopy.isError)
            #expect(fromCopy.text == notYours("agent-a1"))
        }
        let copyMerge = await call(fixture, DrakkarMCPTools.mergeWorkspace, agent: copyAgent.agentID)
        #expect(copyMerge.isError)
        #expect(copyMerge.text == "Not merged: agent-a1 is not a workspace: only workspaces merge.")
        let copyDelete = await call(fixture, DrakkarMCPTools.deleteWorkspace, agent: copyAgent.agentID)
        #expect(copyDelete.isError)
        #expect(copyDelete.text == "Not deleted: agent-a1 is not a workspace: only workspaces are deleted here.")
        for kept in [child.path, other.path, copy, fixture.parent.path] { #expect(disk.exists(kept)) }
    }

    // MARK: - Merged children

    @Test("A merged, clean child whose agent stopped is removed with Undo, its agent kept; Undo brings it back")
    func removesMergedChild() async throws {
        let fixture = try await parentOnDisk()
        let project = fixture.project
        let child = try await child(fixture)
        let path = child.path
        let tab = try #require(project.tabs(for: child).first)
        let agent = try #require(tab.agentPane)
        try await commitAndMerge(child, into: fixture)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { project.notice != nil })
        #expect(!project.workspaces.contains { $0 === child })
        #expect(!fixture.disk.exists(path))
        #expect(project.tabs(for: child).isEmpty)
        guard case .removedMerged(let title, _, let undo) = project.notice else {
            Issue.record("expected the removal notice, got \(String(describing: project.notice))")
            return
        }
        #expect(title == "form merged into login-redirect · removed")
        #expect(!project.tabs.contains { $0 === tab })
        // The branch goes only at the purge.
        #expect(try await fixture.disk.git("branch", "--list", "feature/form", in: fixture.disk.repo()) != "")

        await project.removals.undoMergedRemoval(undo)
        #expect(fixture.disk.exists(path))
        let restored = try #require(
            project.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(path) }
        )
        let reopened = try #require(project.tabs(for: restored).first { $0.agentPane?.id == agent.id })
        #expect(reopened.agentPane?.status == .stopped)

        // Merged, clean and idle as before, but the user brought it back: it stays, here and after a relaunch.
        project.notice = nil
        project.removals.scheduleMergeChecks(after: [restored])
        await project.refreshGit()
        try await Task.sleep(for: .seconds(1))
        #expect(project.notice == nil)
        #expect(fixture.disk.exists(path))
        #expect(project.workspaces.contains { $0 === restored })
        #expect(restored.isMerged)
    }

    @Test("A child's tab of two agents closes with it, the tools know its agents no more; Undo opens it whole")
    func twoAgentsUndo() async throws {
        let fixture = try await parentOnDisk()
        let project = fixture.project
        let child = try await child(fixture)
        let path = child.path
        let tab = try #require(project.tabs(for: child).first)
        let first = try #require(tab.agentPane)
        let second = try #require(project.tabState.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { second.command != nil })
        fixture.disk.app.handle(ClaudeHookEvent(name: .stop, sessionID: second.hookSession, agentID: second.agentID))
        try await commitAndMerge(child, into: fixture)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { project.notice != nil })
        #expect(!project.tabs.contains { $0 === tab })
        let list = await fixture.broker.call(
            tool: DrakkarMCPTools.listWorkspaces,
            arguments: [:],
            agentID: first.agentID
        )
        #expect(list.isError)
        guard case .removedMerged(_, _, let undo) = project.notice else {
            Issue.record("expected the removal notice, got \(String(describing: project.notice))")
            return
        }

        await project.removals.undoMergedRemoval(undo)
        let restored = try #require(
            project.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(path) }
        )
        let reopened = try #require(project.tabs(for: restored).first { $0.agentPane?.id == first.id })
        #expect(reopened.orderedPanes.map(\.id) == [first.id, second.id])
        #expect(reopened.orderedPanes.allSatisfy { $0.status == .stopped && $0.command == nil })
    }

    @Test("A renamed child's marker takes the new branch, and the child is still removed once merged")
    func renamedChildStillRemoved() async throws {
        let fixture = try await parentOnDisk()
        let project = fixture.project
        let child = try await child(fixture)
        try await project.worktrees.renameBranch(of: child, from: "feature/form", to: "feature/form-renamed")
        let marker = try await TestMarkers(git: fixture.disk.client).read(in: child.path)
        #expect(marker?.branch == "feature/form-renamed")
        #expect(child.branch == "feature/form-renamed")

        try await commitAndMerge(child, into: fixture)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { project.notice != nil })
        guard case .removedMerged = project.notice else {
            Issue.record("expected the removal notice, got \(String(describing: project.notice))")
            return
        }
        #expect(!project.workspaces.contains { $0 === child })
    }

    @Test("The purge deletes the branch of a removed merged child, though main does not hold it")
    func purgesMergedChildBranch() async throws {
        let fixture = try await parentOnDisk()
        let project = fixture.project
        let child = try await child(fixture)
        try await commitAndMerge(child, into: fixture)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { project.notice != nil })
        guard case .removedMerged = project.notice else {
            Issue.record("expected the removal notice, got \(String(describing: project.notice))")
            return
        }
        await fixture.disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await fixture.disk.git("branch", "--list", "feature/form", in: fixture.disk.repo()) == "")
        #expect(try await fixture.disk.git("branch", "--list", "feature/login-redirect", in: fixture.disk.repo()) != "")
    }

    @Test("A merged child with uncommitted changes stays and shows merged")
    func dirtyStays() async throws {
        let fixture = try await parentOnDisk()
        let child = try await child(fixture)
        try await commitAndMerge(child, into: fixture)
        try fixture.disk.write("notes.txt", "wip\n", in: child.path)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { child.isMerged })
        #expect(await eventually { fixture.project.removals.mergeCheckTask == nil })
        #expect(fixture.project.workspaces.contains { $0 === child })
    }

    @Test("A merged child whose setup runs again stays")
    func setupRunningStays() async throws {
        let fixture = try await parentOnDisk()
        let child = try await child(fixture)
        try await commitAndMerge(child, into: fixture)
        // As run_workspace_setup marks it, before the agent stops.
        fixture.project.setups.running[PathKey.normalized(child.path)] = "make"
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { child.isMerged })
        #expect(await eventually { fixture.project.removals.mergeCheckTask == nil })
        #expect(fixture.project.workspaces.contains { $0 === child })
        #expect(fixture.disk.exists(child.path))
    }

    @Test("A merged child whose agent works stays; one that never committed stays too")
    func workingOrFreshStays() async throws {
        let fixture = try await parentOnDisk()
        let project = fixture.project
        let working = try await child(fixture, name: "form")
        let fresh = try await child(fixture, name: "empty")
        try await commitAndMerge(working, into: fixture)
        try await stopAgent(of: fresh, in: fixture)
        await project.refreshGit()
        #expect(await eventually { working.isMerged })
        #expect(await eventually { project.removals.mergeCheckTask == nil })
        #expect(project.workspaces.contains { $0 === working })
        #expect(project.workspaces.contains { $0 === fresh })
        #expect(!fresh.isMerged)
    }

    @Test("A merged child whose agent's turn ended with a background shell running stays until the shell is done")
    func backgroundShellStays() async throws {
        let fixture = try await parentOnDisk()
        let project = fixture.project
        let child = try await child(fixture)
        let pane = try #require(project.tabs(for: child).first?.agentPane)
        #expect(await eventually { pane.command != nil })
        try await commitAndMerge(child, into: fixture)
        let shell = #"[{"id":"b1","type":"shell","status":"running","description":"server","command":"npm run dev"}]"#
        func stop(_ tasks: String) throws {
            let json =
                #"{"hook_event_name":"Stop","session_id":"\#(pane.hookSession)","stop_hook_active":false,"#
                + #""background_tasks":\#(tasks)}"#
            fixture.disk.app.handle(try ClaudeHookEvent(json: Data(json.utf8), agentID: pane.agentID))
        }
        try stop(shell)
        #expect(pane.statusWord == "waiting · 1 shell")
        await project.refreshGit()
        #expect(await eventually { child.isMerged })
        #expect(await eventually { project.removals.mergeCheckTask == nil })
        #expect(project.workspaces.contains { $0 === child })

        try stop("[]")
        #expect(await eventually { !project.workspaces.contains { $0 === child } })
    }

    @Test("A child the user made shows merged after a merge from a terminal but is never removed by itself")
    func userChildStays() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project) = (fixture.disk, fixture.project)
        await project.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "manual",
                base: "feature/login-redirect",
                agent: .shell,
                parent: fixture.parent.path,
                parentBranch: "feature/login-redirect"
            )
        )
        await project.refreshGit()
        let child = try #require(project.children(of: fixture.parent).first)
        #expect(child.record.createdBy == .user)
        // Without its shell, which would keep any child, only who made it keeps it.
        for tab in project.tabs(for: child) {
            project.tabState.removeTab(tab)
        }
        // A count sees the branch ahead before the merge, as a background refresh may anyway: the
        // merge is then one from a terminal, and the row says "merged".
        try disk.write("form.txt", "form\n", in: child.path)
        try await disk.commitAll("form", in: child.path)
        await project.refreshGit()
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge", "feature/manual", in: fixture.parent.path)
        await project.refreshGit()
        #expect(await eventually { child.isMerged })
        #expect(await eventually { project.removals.mergeCheckTask == nil })
        #expect(project.workspaces.contains { $0 === child })
        #expect(disk.exists(child.path))
        #expect(project.notice == nil)
    }

    @Test("A merged child on a branch its agent checked out shows merged but stays, and that branch too")
    func otherBranchStays() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project) = (fixture.disk, fixture.project)
        let child = try await child(fixture)
        // Not the branch made for the child: the purge would delete it with -D.
        try await disk.git("checkout", "--quiet", "-b", "develop", in: child.path)
        try disk.write("dev.txt", "dev\n", in: child.path)
        try await disk.commitAll("dev", in: child.path)
        try await disk.git("merge", "--no-ff", "--quiet", "-m", "merge", "develop", in: fixture.parent.path)
        await project.refreshGit()
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { child.isMerged })
        #expect(await eventually { project.removals.mergeCheckTask == nil })
        #expect(project.workspaces.contains { $0 === child })
        #expect(project.notice == nil)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.git("branch", "--list", "develop", in: disk.repo()) != "")
    }

    @Test("A child only synced with its parent, then renamed, is not merged and stays")
    func syncedOrRenamedStays() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project, parent) = (fixture.disk, fixture.project, fixture.parent)
        let child = try await child(fixture)
        try disk.write("more.txt", "more\n", in: parent.path)
        try await disk.commitAll("more parent work", in: parent.path)
        try await disk.git("merge", "--quiet", "--ff-only", "feature/login-redirect", in: child.path)
        try await stopAgent(of: child, in: fixture)
        await project.refreshGit()
        #expect(await eventually { project.removals.mergeCheckTask == nil })
        #expect(!child.isMerged)
        #expect(project.workspaces.contains { $0 === child })

        try await disk.git("branch", "--move", "feature/form", "feature/form-2", in: child.path)
        await project.refreshGit()
        #expect(await eventually { project.removals.mergeCheckTask == nil })
        #expect(!child.isMerged)
        #expect(project.workspaces.contains { $0 === child })
        #expect(project.notice == nil)
    }

    @Test("A merged child seen ahead before goes after a fast-forward merge too")
    func fastForwardAfterSeenAhead() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project) = (fixture.disk, fixture.project)
        let child = try await child(fixture)
        try disk.write("form.txt", "form\n", in: child.path)
        try await disk.commitAll("form", in: child.path)
        await project.refreshGit()
        #expect(await eventually { child.wasAhead })
        try await disk.git("merge", "--quiet", "--ff-only", "feature/form", in: fixture.parent.path)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { project.notice != nil })
        #expect(!project.workspaces.contains { $0 === child })
    }

    @Test("A merged child with a shell tab shows merged but stays with its tabs")
    func shellTabStays() async throws {
        let fixture = try await parentOnDisk()
        let project = fixture.project
        let child = try await child(fixture)
        let shell = project.tabState.addTab(in: child.path, kind: .shell, start: nil)
        try await commitAndMerge(child, into: fixture)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { child.isMerged })
        #expect(await eventually { project.removals.mergeCheckTask == nil })
        #expect(project.workspaces.contains { $0 === child })
        #expect(project.tabs(for: child).contains { $0 === shell })
        #expect(project.notice == nil)
    }

    @Test("A Delete of a child Drakkar is removing is refused, and the removal leaves a child the user claimed")
    func removalAndDeleteExclude() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project) = (fixture.disk, fixture.project)
        let child = try await child(fixture)
        let key = PathKey.normalized(child.path)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(child)
        let choice = try review.deleteDialog().defaultChoice
        project.removals.finishingByUser.insert(key)
        await review.finish.runDelete(choice: choice)
        guard case .failure(let title, _) = review.notice else {
            Issue.record("expected a refusal, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "form not deleted")
        #expect(disk.exists(child.path))
        #expect(project.removals.finishingByUser.contains(key))
        // A Review dialog open about it keeps it from the host's removal too.
        review.closeDialog()

        // The user's Merge or Delete holds it: the merge check leaves it.
        try await commitAndMerge(child, into: fixture)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { project.removals.mergeCheckTask == nil })
        #expect(project.workspaces.contains { $0 === child })
        project.removals.finishingByUser.remove(key)
        await project.refreshGit()
        #expect(await eventually { project.notice != nil })
        #expect(!project.workspaces.contains { $0 === child })
    }

    @Test("The purge keeps the branch of a removed merged child when the parent undid the merge")
    func purgeKeepsUnmergedBranch() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project) = (fixture.disk, fixture.project)
        let child = try await child(fixture)
        try await commitAndMerge(child, into: fixture)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { project.notice != nil })
        guard case .removedMerged = project.notice else {
            Issue.record("expected the removal notice, got \(String(describing: project.notice))")
            return
        }
        try await disk.git("reset", "--quiet", "--hard", "HEAD~1", in: fixture.parent.path)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.git("branch", "--list", "feature/form", in: disk.repo()) != "")
    }

    @Test("A child squashed into its parent is merged and removed; the purge deletes its branch")
    func squashedChildRemoved() async throws {
        let fixture = try await parentOnDisk()
        let (disk, project) = (fixture.disk, fixture.project)
        let child = try await child(fixture)
        try disk.write("form.txt", "form\n", in: child.path)
        try await disk.commitAll("form", in: child.path)
        try await disk.git("merge", "--squash", "--quiet", try #require(child.branch), in: fixture.parent.path)
        try await disk.commitAll("form, squashed", in: fixture.parent.path)
        try await stopAgent(of: child, in: fixture)
        #expect(await eventually { project.notice != nil })
        guard case .removedMerged = project.notice else {
            Issue.record("expected the removal notice, got \(String(describing: project.notice))")
            return
        }
        #expect(!project.workspaces.contains { $0 === child })
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try await disk.git("branch", "--list", "feature/form", in: disk.repo()) == "")
    }
}
