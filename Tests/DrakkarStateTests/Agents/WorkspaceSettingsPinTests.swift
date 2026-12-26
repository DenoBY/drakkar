import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of `workspace_settings` to the agents of this Mac: a project's of one repository, the main
/// checkout's of a folder of several, and the refusals Scratch's agent gets.
@Suite("Workspace settings' answers", .serialized, .hangGuard)
@MainActor
struct WorkspaceSettingsPinTests {
    private static let sharedPreset =
        #",{"agent":"claude","path":"AGENTS.md","#
        + #""state":"synced without an entry, when the project has it and git ignores it"}"#

    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let tools: DrakkarTools
        /// The pane of the agent in the main checkout.
        let agent: String

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], agent: String? = nil) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent ?? self.agent)
        }

        func read(_ arguments: [String: JSONValue] = [:]) async -> MCPToolResult {
            await call(WorkspaceSettingsMCPTools.workspaceSettings, arguments)
        }
    }

    private func fixture(
        repositories: [String] = ["repo"],
        folder: String = "repo",
        prepare: (DiskWorkspaces) async throws -> Void = { _ in }
    ) async throws -> Fixture {
        let disk = try await DiskWorkspaces(repositories: repositories, hostPreferences: true, hostRunLog: true)
        try await prepare(disk)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo(folder))
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        return Fixture(disk: disk, project: project, tools: DrakkarTools(app: disk.app), agent: pane.agentID)
    }

    /// Expects exactly `text`, an error or an answer.
    private func pin(
        _ result: MCPToolResult,
        _ text: String,
        error: Bool = false,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(result.isError == error, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    /// A run with a fixed start and duration, so the answer is the same each time.
    private static func run(_ command: String, _ result: WorkspaceCommandRun.Result, output: String)
        -> WorkspaceCommandRun
    {
        WorkspaceCommandRun(
            command: command,
            started: Date(timeIntervalSince1970: 1_790_000_000),
            duration: 2.34,
            result: result,
            output: output
        )
    }

    /// How the answer writes the start of ``run(_:_:output:)``.
    private static var started: String {
        Date(timeIntervalSince1970: 1_790_000_000).formatted(Date.ISO8601FormatStyle(timeZone: .current))
    }

    private static func key(_ url: URL) -> String { PathKey.normalized(url) }

    // MARK: - One repository

    @Test("The user's own settings on this Mac, a workspace's last runs, the deleted one's teardown, two machines")
    func ownSettings() async throws {
        let fixture = try await fixture { disk in
            try disk.write(".gitignore", ".env\n", in: disk.repo())
            try await disk.commitAll("ignore", in: disk.repo())
            try disk.write(".env", "KEY=1\n", in: disk.repo())
        }
        let project = fixture.project
        let workspace = try await fixture.disk.newWorkspace(in: project, type: "feature", name: "search")
        project.updatePreferences { entry in
            entry.setupCommand = "make up"
            entry.fullSetupCommand = "make full"
            entry.teardownCommand = "make down"
            entry.copyPaths = [".env", "vendor/"]
            entry.workspaceSetupAnswered = true
        }
        let runs = project.services.workspaceRuns
        let key = Self.key(workspace.path)
        runs.record(Self.run("make up", .succeeded, output: "up"), as: .setup, in: key)
        runs.record(Self.run("make full", .failed(status: 3), output: "full\nbroke"), as: .fullSetup, in: key)
        runs.record(Self.run("make down", .succeeded, output: ""), as: .teardown, in: key)
        runs.recordRemoved(
            RemovedWorkspaceRun(workspace: "billing", run: Self.run("make down", .succeeded, output: "down")),
            in: Self.key(project.project.root)
        )
        fixture.disk.app.sharedFiles.standIns[SharedFilesRunner.key(of: project)] = [
            SharedFilesMachine(id: "mac", name: "This Mac", isThisMac: true, store: project),
            SharedFilesMachine(id: "box", name: "HardBox", isThisMac: false, store: project),
        ]
        let started = Self.started

        pin(
            await fixture.read(),
            #"{"last_teardown_of_a_deleted_workspace":{"command":"make down","duration_seconds":2.3,"#
                + #""exit_status":0,"output":"down","result":"succeeded","started":"\#(started)","#
                + #""workspace":"billing"},"settings":{"brought_by_drakkar":[],"commands":"the user's own: they "#
                + #"run without asking","copy":[{"mode":"copy","path":".env"},{"mode":"copy","#
                + #""path":"vendor/"}],"copy_read_from":"this Mac","full_setup":"make full","#
                + #""machines":["This Mac","HardBox"],"machines_note":"Entries marked shared are kept the same "#
                + #"on every machine by the user; you can ask for another with save_workspace_settings shared,"#
                + #" which waits for the user's Allow.","presets":[{"agent":"claude","path":"CLAUDE.md","#
                + #""state":"synced without an entry, when the project has it and git ignores it"},"#
                + #"{"agent":"claude","path":".claude","state":"synced without an entry,"#
                + #" when the project has it and git ignores it"},{"agent":"claude","path":"CLAUDE.local.md","#
                + #""state":"synced without an entry, when the project has it and git ignores it"}"#
                + Self.sharedPreset + #"],"#
                + #""setup":"make up","stored_in":"This Mac: in Drakkar's own settings, not in the repository","#
                + #""teardown":"make down"},"workspaces":[{"full_setup":{"command":"make full","#
                + #""duration_seconds":2.3,"exit_status":3,"output":"full\nbroke","result":"failed with exit "#
                + #"status 3","started":"\#(started)"},"setup":{"command":"make up","duration_seconds":2.3,"#
                + #""exit_status":0,"output":"up","result":"succeeded","started":"\#(started)"},"#
                + #""teardown":{"command":"make down","duration_seconds":2.3,"exit_status":0,"#
                + #""result":"succeeded","started":"\#(started)"},"workspace":"search"}]}"#
        )
    }

    @Test("What runs now in a workspace: its setup, its full setup, its removal")
    func runningNow() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let setup = try await fixture.disk.newWorkspace(in: project, type: "feature", name: "setup")
        let full = try await fixture.disk.newWorkspace(in: project, type: "feature", name: "full")
        let removed = try await fixture.disk.newWorkspace(in: project, type: "feature", name: "removed")
        project.updatePreferences { entry in
            entry.setupCommand = "make up"
            entry.workspaceSetupAnswered = true
        }
        project.setups.running[Self.key(setup.path)] = "make up"
        project.setups.runningFull[Self.key(full.path)] = "make full"
        project.removals.removingWorktrees.insert(Self.key(removed.path))
        defer {
            project.setups.running = [:]
            project.setups.runningFull = [:]
            project.removals.removingWorktrees = []
        }

        pin(
            await fixture.read(),
            #"{"settings":{"brought_by_drakkar":[],"commands":"the user's own: they run without asking","#
                + #""copy":[{"mode":"copy","path":".env*"},{"mode":"copy","path":".claude/settings.local.json"}],"#
                + #""copy_read_from":"this Mac","full_setup":null,"presets":[{"agent":"claude","#
                + #""path":"CLAUDE.md","state":"synced without an entry, when the project has it and git ignores "#
                + #"it"},{"agent":"claude","path":".claude","state":"synced without an entry,"#
                + #" when the project has it and git ignores it"},{"agent":"claude","path":"CLAUDE.local.md","#
                + #""state":"synced without an entry, when the project has it and git ignores it"}"#
                + Self.sharedPreset + #"],"#
                + #""setup":"make up","stored_in":"This Mac: in Drakkar's own settings, not in the repository","#
                + #""teardown":null},"workspaces":[{"now":"a setup or teardown is running","#
                + #""setup":"no run recorded","workspace":"setup"},{"now":"the full setup is running","#
                + #""setup":"no run recorded","workspace":"full"},{"now":"a setup or teardown is running","#
                + #""setup":"no run recorded","workspace":"removed"}]}"#
        )
    }

    @Test("Settings in the project's file kept local: stored in, read from, brought by Drakkar, not allowed yet")
    func fileKeptLocal() async throws {
        let fixture = try await fixture { disk in
            try disk.write(
                WorkspaceConfig.relativePath,
                #"{"setup": "sh .drakkar/workspace/setup.sh", "copy": [".env"]}"#,
                in: disk.repo()
            )
            try disk.write(".drakkar/workspace/setup.sh", "echo set\n", in: disk.repo())
        }
        #expect(await fixture.project.settings.setWorkspaceFileSharing(.keptLocal))

        pin(
            await fixture.read(),
            #"{"settings":{"brought_by_drakkar":[".drakkar/workspace/ (setup.sh): kept out of git,"#
                + #" copied into every workspace and agent copy"],"commands":"not allowed yet: Workspace settings "#
                + #"has no Allow for this: Drakkar asks the user (Run this setup?) when a new workspace is made","#
                + #""copy":[{"mode":"copy","path":".env"}],"copy_read_from":".drakkar/workspace/workspace.json","#
                + #""full_setup":null,"presets":[{"agent":"claude","path":"CLAUDE.md","state":"synced without "#
                + #"an entry, when the project has it and git ignores it"},{"agent":"claude","#
                + #""path":".claude","state":"synced without an entry, when the project has it and git ignores "#
                + #"it"},{"agent":"claude","path":"CLAUDE.local.md","state":"synced without an entry,"#
                + #" when the project has it and git ignores it"}"#
                + Self.sharedPreset + #"],"setup":"sh .drakkar/workspace/setup.sh","#
                + #""stored_in":"Project: .drakkar/workspace/workspace.json, Kept local (.drakkar/workspace/ "#
                + #"is kept out of git)","teardown":null},"workspaces":[]}"#
        )
    }

    @Test("Settings in the project's file committed and allowed")
    func fileCommitted() async throws {
        let fixture = try await fixture { disk in
            try disk.write(
                WorkspaceConfig.relativePath,
                #"{"setup": "true", "teardown": "true --down"}"#,
                in: disk.repo()
            )
            try await disk.commitAll("settings", in: disk.repo())
        }
        let commands = try #require(fixture.project.settings.snapshot().approvable)
        fixture.project.updatePreferences { $0.approvedCommands = [commands] }

        pin(
            await fixture.read(),
            #"{"settings":{"brought_by_drakkar":[],"commands":"allowed by the user: they run while "#
                + #".drakkar/workspace/ stays as it was allowed","copy":[{"mode":"copy","path":".env*"},"#
                + #"{"mode":"copy","path":".claude/settings.local.json"}],"#
                + #""copy_read_from":".drakkar/workspace/workspace.json","#
                + #""full_setup":null,"presets":[{"agent":"claude","path":"CLAUDE.md","state":"synced without "#
                + #"an entry, when the project has it and git ignores it"},{"agent":"claude","#
                + #""path":".claude","state":"synced without an entry, when the project has it and git ignores "#
                + #"it"},{"agent":"claude","path":"CLAUDE.local.md","state":"synced without an entry,"#
                + #" when the project has it and git ignores it"}"#
                + Self.sharedPreset + #"],"setup":"true","#
                + #""stored_in":"Project: .drakkar/workspace/workspace.json,"#
                + #" Committed (goes to git with the code)","teardown":"true --down"},"workspaces":[]}"#
        )
    }

    @Test("A setup the agent saved waits for the user's Allow, and so does a synced line git sees")
    func waitingForAllow() async throws {
        let fixture = try await fixture { disk in try disk.write(".env", "text\n", in: disk.repo()) }
        fixture.project.updatePreferences { entry in
            entry.setupCommand = "echo mine"
            entry.workspaceSetupAnswered = true
        }
        let saved = await fixture.call(
            WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            ["setup": "npm ci", "copy": [["path": ".env", "mode": "sync"]]]
        )
        #expect(!saved.isError, "\(saved.text)")

        pin(
            await fixture.read(),
            #"{"settings":{"brought_by_drakkar":[],"commands":"the user's own: they run without asking. Not applied "#
                + #"yet: a change of setup waits for the user's Allow in Workspace settings, see "#
                + #"waiting_for_allow.request","copy":[{"mode":"sync","note":"waits for the user's "#
                + #"Allow: git does not ignore it here, so new workspaces do not sync it yet","#
                + #""path":".env"}],"copy_read_from":"this Mac","full_setup":null,"presets":[{"agent":"claude","#
                + #""path":"CLAUDE.md","state":"synced without an entry, when the project has it and git ignores "#
                + #"it"},{"agent":"claude","path":".claude","state":"synced without an entry,"#
                + #" when the project has it and git ignores it"},{"agent":"claude","path":"CLAUDE.local.md","#
                + #""state":"synced without an entry, when the project has it and git ignores it"}"#
                + Self.sharedPreset + #"],"#
                + #""setup":"echo mine","stored_in":"This Mac: in Drakkar's own settings, not in the repository","#
                + #""teardown":null,"waiting_for_allow":{"request":{"by":"shell in repo · main","#
                + #""note":"Until then setup works as before.","setup":"npm ci"},"sync":[".env"]}},"workspaces":[]}"#
        )
    }

    @Test("The refusals of a project of one repository")
    func refusals() async throws {
        let fixture = try await fixture()
        let name = fixture.project.project.name
        pin(
            await fixture.read(["x": 1]),
            "`x` is not an argument: workspace_settings takes only project.",
            error: true
        )
        pin(
            await fixture.read(["project": 1]),
            "`project` must be a string: a project's name, as workspace_info lists it.",
            error: true
        )
        pin(
            await fixture.read(["project": "other"]),
            "`project` is only for a folder of several repositories; repo is one repository: leave it "
                + "out.",
            error: true
        )
        pin(
            await fixture.read(["project": .string(name.uppercased())]),
            #"{"settings":{"brought_by_drakkar":[],"commands":"none: no setup, no full setup and no teardown","#
                + #""copy":[{"mode":"copy","path":".env*"},{"mode":"copy","path":".claude/settings.local.json"}],"#
                + #""copy_read_from":"this Mac","full_setup":null,"presets":[{"agent":"claude","#
                + #""path":"CLAUDE.md","state":"synced without an entry, when the project has it and git ignores "#
                + #"it"},{"agent":"claude","path":".claude","state":"synced without an entry,"#
                + #" when the project has it and git ignores it"},{"agent":"claude","path":"CLAUDE.local.md","#
                + #""state":"synced without an entry, when the project has it and git ignores it"}"#
                + Self.sharedPreset + #"],"#
                + #""setup":null,"stored_in":"This Mac: in Drakkar's own settings, not in the repository","#
                + #""teardown":null},"workspaces":[]}"#
        )
    }

    // MARK: - A folder of several repositories

    /// Makes the workspace `name` of `projects` through the agent's tool and waits until its agent starts.
    private func group(_ fixture: Fixture, _ name: String, projects: [String]) async throws -> WorkspaceGroup {
        let task: JSONValue = [
            "task": .string("Do \(name)"), "name": .string(name), "type": "feature",
            "projects": .array(projects.map(JSONValue.string)),
        ]
        let result = await fixture.call(DrakkarMCPTools.createWorkspaces, ["tasks": [task]])
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
        for member in fixture.project.members { await member.refreshGit() }
        let model = try #require(fixture.project.workspaces.first { fixture.project.toolName(of: $0) == name })
        #expect(await eventually { !fixture.project.tabs(for: model).isEmpty })
        return try #require(fixture.project.groups.workspaceGroup(of: model))
    }

    private func folder() async throws -> Fixture {
        try await fixture(repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"], folder: "ivroshe")
    }

    @Test("The folder's summary: each project's place, ports, setup, commands, last runs and what runs now")
    func folderSummary() async throws {
        let fixture = try await folder()
        let root = fixture.project
        let group = try await group(fixture, "form", projects: ["api", "web"])
        let web = try #require(root.members.first { $0.project.name == "web" })
        web.updatePreferences { entry in
            entry.setupCommand = "make web"
            entry.workspaceSetupAnswered = true
        }
        let api = try #require(root.members.first { $0.project.name == "api" })
        let webTree = try #require(group.member(of: fixture.disk.repo("ivroshe/web"))).worktree
        let apiTree = try #require(group.member(of: fixture.disk.repo("ivroshe/api"))).worktree
        web.services.workspaceRuns.record(
            Self.run("make web", .failed(status: 2), output: "no"),
            as: .setup,
            in: Self.key(webTree)
        )
        api.setups.running[Self.key(apiTree)] = "make api"
        defer { api.setups.running = [:] }
        let started = Self.started

        pin(
            await fixture.read(),
            #"{"folder":{"brought_by_drakkar":[],"commands":"none: no setup, no full setup and no teardown","#
                + #""copy":[{"mode":"copy","path":".env*"},{"mode":"copy","path":".claude/settings.local.json"}],"#
                + #""copy_read_from":"this Mac","full_setup":null,"name":"ivroshe","presets":[{"agent":"claude","#
                + #""path":"CLAUDE.md","state":"synced without an entry, when the project has it and git ignores "#
                + #"it"},{"agent":"claude","path":".claude","state":"synced without an entry,"#
                + #" when the project has it and git ignores it"},{"agent":"claude","path":"CLAUDE.local.md","#
                + #""state":"synced without an entry, when the project has it and git ignores it"}"#
                + Self.sharedPreset + #"],"#
                + #""setup":null,"stored_in":"This Mac: in Drakkar's own settings, not in the repository","#
                + #""teardown":null},"projects":[{"commands":"none: no setup, no full setup and no teardown","#
                + #""place":0,"ports":"$DRAKKAR_GROUP_PORT_BASE + 0 to $DRAKKAR_GROUP_PORT_BASE + 9; its own "#
                + #"setup gets them as $PORT and $DRAKKAR_PORT_BASE","project":"api","setup":null,"#
                + #""workspaces":[{"now":"a setup or teardown is running","setup":"no run recorded","#
                + #""workspace":"form"}]},{"commands":"none: no setup, no full setup and no teardown","#
                + #""place":1,"ports":"$DRAKKAR_GROUP_PORT_BASE + 10 to $DRAKKAR_GROUP_PORT_BASE + 19; its own "#
                + #"setup gets them as $PORT and $DRAKKAR_PORT_BASE","project":"docs","setup":null,"#
                + #""workspaces":[]},{"commands":"the user's own: they run without asking","#
                + #""place":2,"ports":"$DRAKKAR_GROUP_PORT_BASE + 20 to $DRAKKAR_GROUP_PORT_BASE + 29; its own "#
                + #"setup gets them as $PORT and $DRAKKAR_PORT_BASE","project":"web","setup":"make web","#
                + #""workspaces":[{"setup":{"command":"make web","duration_seconds":2.3,"#
                + #""exit_status":2,"output":"no","result":"failed with exit status 2","started":"\#(started)"},"#
                + #""workspace":"form"}]}]}"#
        )
        pin(
            await fixture.read(["project": "web"]),
            #"{"settings":{"brought_by_drakkar":[],"commands":"the user's own: they run without asking","#
                + #""copy":[{"mode":"copy","path":".env*"},{"mode":"copy","path":".claude/settings.local.json"}],"#
                + #""copy_read_from":"this Mac","full_setup":null,"presets":[{"agent":"claude","#
                + #""path":"CLAUDE.md","state":"synced without an entry, when the project has it and git ignores "#
                + #"it"},{"agent":"claude","path":".claude","state":"synced without an entry,"#
                + #" when the project has it and git ignores it"},{"agent":"claude","path":"CLAUDE.local.md","#
                + #""state":"synced without an entry, when the project has it and git ignores it"}"#
                + Self.sharedPreset + #"],"#
                + #""setup":"make web","stored_in":"This Mac: in Drakkar's own settings,"#
                + #" not in the repository","teardown":null},"workspaces":[{"setup":{"command":"make web","#
                + #""duration_seconds":2.3,"exit_status":2,"output":"no","result":"failed with exit status 2","#
                + #""started":"\#(started)"},"workspace":"form"}]}"#
        )
        pin(
            await fixture.read(["project": "nope"]),
            "nope is not a project of ivroshe: its projects are api, docs and web.",
            error: true
        )
    }

    @Test("A folder's project whose settings the agent saved waits for Allow in the summary")
    func folderWaiting() async throws {
        let fixture = try await folder()
        let saved = await fixture.call(
            WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            ["project": "docs", "setup": "npm ci"]
        )
        #expect(!saved.isError, "\(saved.text)")

        pin(
            await fixture.read(),
            #"{"folder":{"brought_by_drakkar":[],"commands":"none: no setup, no full setup and no teardown","#
                + #""copy":[{"mode":"copy","path":".env*"},{"mode":"copy","path":".claude/settings.local.json"}],"#
                + #""copy_read_from":"this Mac","full_setup":null,"name":"ivroshe","presets":[{"agent":"claude","#
                + #""path":"CLAUDE.md","state":"synced without an entry, when the project has it and git ignores "#
                + #"it"},{"agent":"claude","path":".claude","state":"synced without an entry,"#
                + #" when the project has it and git ignores it"},{"agent":"claude","path":"CLAUDE.local.md","#
                + #""state":"synced without an entry, when the project has it and git ignores it"}"#
                + Self.sharedPreset + #"],"#
                + #""setup":null,"stored_in":"This Mac: in Drakkar's own settings, not in the repository","#
                + #""teardown":null},"projects":[{"commands":"none: no setup, no full setup and no teardown","#
                + #""place":0,"ports":"$DRAKKAR_GROUP_PORT_BASE + 0 to $DRAKKAR_GROUP_PORT_BASE + 9; its own "#
                + #"setup gets them as $PORT and $DRAKKAR_PORT_BASE","project":"api","setup":null,"#
                + #""workspaces":[]},{"commands":"none: no setup, no full setup and no teardown. Not "#
                + #"applied yet: a change of setup waits for the user's Allow in Workspace settings, see "#
                + #"waiting_for_allow.request","place":1,"ports":"$DRAKKAR_GROUP_PORT_BASE + 10 to "#
                + #"$DRAKKAR_GROUP_PORT_BASE "#
                + #"+ 19; its own setup gets them as $PORT and $DRAKKAR_PORT_BASE","project":"docs","#
                + #""setup":null,"waiting_for_allow":{"request":{"by":"shell in ivroshe · ivroshe","#
                + #""note":"The new setup does not run until then.","setup":"npm "#
                + #"ci"}},"workspaces":[]},{"commands":"none: no setup, no full setup and no "#
                + #"teardown","place":2,"ports":"$DRAKKAR_GROUP_PORT_BASE + 20 to $DRAKKAR_GROUP_PORT_BASE + "#
                + #"29; its own setup gets them as $PORT and $DRAKKAR_PORT_BASE","project":"web","#
                + #""setup":null,"workspaces":[]}]}"#
        )
    }

    // MARK: - Scratch

    @Test("Scratch's agent has no workspace settings: each tool is refused")
    func scratch() async throws {
        let fixture = try await fixture()
        fixture.disk.app.scratch.show()
        #expect(await eventually { fixture.disk.app.scratch.activeTab?.pane != nil })
        let agent = try #require(fixture.disk.app.scratch.activeTab?.pane?.agentID)
        for tool in WorkspaceSettingsMCPTools.names.sorted() {
            pin(
                await fixture.call(tool, agent: agent),
                "\(tool) isn't for you, the agent in Scratch: Scratch is away from projects and workspaces.",
                error: true
            )
        }
    }
}
