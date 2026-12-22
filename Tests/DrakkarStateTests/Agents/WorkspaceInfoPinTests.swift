import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of `workspace_info` to the agents of this Mac: in a workspace, its child, the main checkout of a
/// folder of several repositories and a workspace of several, an agent's copy, an outside worktree, a workspace whose
/// rebase stopped, with its full setup and its synced files.
@Suite("Workspace info's answers", .serialized, .hangGuard)
@MainActor
struct WorkspaceInfoPinTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let tools: DrakkarTools
        /// The pane of the agent in the main checkout.
        let agent: String

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], agent: String? = nil) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent ?? self.agent)
        }

        func info(of agent: String? = nil) async -> MCPToolResult {
            await call(DrakkarMCPTools.workspaceInfo, agent: agent)
        }

        /// The pane of the shell tab of `workspace`.
        func agent(in workspace: WorkspaceModel) throws -> String {
            try #require(project.tabs(for: workspace).first?.orderedPanes.first).agentID
        }

        /// A pane of a new shell tab in the copy at `path`.
        func newAgent(at path: URL) throws -> String {
            try #require(project.tabState.addTab(in: path, kind: .shell, start: nil).orderedPanes.first).agentID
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

    /// How the answer writes `url`.
    private static func path(_ url: URL) -> String {
        WorkspaceEnvironment.path(of: url)
    }

    /// How the answer writes the block of ports of `workspace`.
    private static func ports(_ workspace: WorkspaceModel) throws -> String {
        let ports = try #require(workspace.record.ports)
        return #"{"base":\#(ports.base),"count":\#(ports.count)}"#
    }

    // MARK: - One repository

    @Test("A workspace: its branch, key, ports and parent, the main checkout")
    func workspace() async throws {
        let fixture = try await fixture()
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project, type: "feature", name: "search")
        let path = Self.path(workspace.path)
        let root = Self.path(fixture.project.project.root)

        pin(
            await fixture.info(of: try fixture.agent(in: workspace)),
            #"{"branch":"feature/search","parent":"main","parent_branch":"main","path":"\#(path)","#
                + #""ports":\#(try Self.ports(workspace)),"project":"repo","project_root":"\#(root)","#
                + #""workspace":"search","workspace_key":"\#(workspace.folderName.replacing("-", with: "_"))"}"#
        )
        pin(
            await fixture.info(),
            #"{"branch":"main","path":"\#(root)","project":"repo","project_root":"\#(root)","workspace":"main"}"#
        )
    }

    @Test("A child names its parent workspace and the parent's branch")
    func child() async throws {
        let fixture = try await fixture()
        let parent = try await fixture.disk.newWorkspace(in: fixture.project, type: "feature", name: "search")
        let task: JSONValue = ["task": "Do form", "name": "form", "type": "feature"]
        let made = await fixture.call(
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [task]],
            agent: try fixture.agent(in: parent)
        )
        #expect(!made.isError, "\(made.text)")
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
        let child = try #require(fixture.project.workspaces.first { $0.name == "form" })
        let path = Self.path(child.path)
        let root = Self.path(fixture.project.project.root)

        pin(
            await fixture.info(of: try fixture.agent(in: child)),
            #"{"branch":"feature/form","parent":"search","parent_branch":"feature/search","path":"\#(path)","#
                + #""ports":\#(try Self.ports(child)),"project":"repo","project_root":"\#(root)","#
                + #""workspace":"form","workspace_key":"\#(child.folderName.replacing("-", with: "_"))"}"#
        )
    }

    @Test("The full setup: its command as set, its last run here, and that it runs now")
    func fullSetup() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let workspace = try await fixture.disk.newWorkspace(in: project, type: "feature", name: "search")
        let agent = try fixture.agent(in: workspace)
        project.updatePreferences { entry in
            entry.fullSetupCommand = "make db\nmake seed"
            entry.workspaceSetupAnswered = true
        }
        let path = Self.path(workspace.path)
        let root = Self.path(project.project.root)
        let key = workspace.folderName.replacing("-", with: "_")
        let ports = try Self.ports(workspace)

        pin(
            await fixture.info(of: agent),
            #"{"branch":"feature/search","full_setup":{"command":"make db\nmake seed"},"parent":"main","#
                + #""parent_branch":"main","path":"\#(path)","ports":\#(ports),"project":"repo","#
                + #""project_root":"\#(root)","workspace":"search","workspace_key":"\#(key)"}"#
        )

        let started = Date(timeIntervalSince1970: 1_790_000_000)
        project.services.workspaceRuns.record(
            WorkspaceCommandRun(
                command: "make db\nmake seed",
                started: started,
                duration: 2.34,
                result: .failed(status: 3),
                output: "db\nbroke"
            ),
            as: .fullSetup,
            in: PathKey.normalized(workspace.path)
        )
        project.setups.runningFull[PathKey.normalized(workspace.path)] = "make db"
        defer { project.setups.runningFull = [:] }
        let when = started.formatted(Date.ISO8601FormatStyle(timeZone: .current))

        pin(
            await fixture.info(of: agent),
            #"{"branch":"feature/search","full_setup":{"command":"make db\nmake seed","last_run":{"#
                + #""command":"make db\nmake seed","duration_seconds":2.3,"exit_status":3,"output":"db\nbroke","#
                + #""result":"failed with exit status 3","started":"\#(when)"},"now":"running"},"parent":"main","#
                + #""parent_branch":"main","path":"\#(path)","ports":\#(ports),"project":"repo","#
                + #""project_root":"\#(root)","workspace":"search","workspace_key":"\#(key)"}"#
        )
    }

    @Test("Synced files a side could not read: each with its side, absolute path and why")
    func unreadableSyncedFiles() async throws {
        let skill = ".claude/skills/build/SKILL.md"
        let fixture = try await fixture { disk in
            try disk.write(".gitignore", ".claude/\n", in: disk.repo())
            try await disk.commitAll("ignore", in: disk.repo())
            try disk.write(skill, "one\n", in: disk.repo())
        }
        let project = fixture.project
        let workspace = try await fixture.disk.newWorkspace(in: project, type: "feature", name: "search")
        let reviewer = ".claude/agents/reviewer.md"
        try fixture.disk.write(reviewer, "reviewer\n", in: workspace.path)
        let unreadable = workspace.path.appending(path: reviewer).path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable) }
        await project.refreshGit()
        await project.agentCopies.agentFileCheckTask?.value
        #expect(workspace.syncsAgentFiles)
        let path = Self.path(workspace.path)
        let root = Self.path(project.project.root)

        pin(
            await fixture.info(of: try fixture.agent(in: workspace)),
            #"{"branch":"feature/search","parent":"main","parent_branch":"main","path":"\#(path)","#
                + #""ports":\#(try Self.ports(workspace)),"project":"repo","project_root":"\#(root)","#
                + #""synced_files_unreadable":[{"path":"\#(Self.path(workspace.path.appending(path: reviewer)))","#
                + #""reason":"Permission denied","side":"workspace"}],"workspace":"search","#
                + #""workspace_key":"\#(workspace.folderName.replacing("-", with: "_"))"}"#
        )
    }

    @Test("A workspace whose rebase stopped keeps its branch's name, with no branch checked out")
    func stoppedRebase() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        try disk.write("shared.txt", "workspace\n", in: workspace.path)
        try await disk.commitAll("workspace", in: workspace.path)
        try disk.write("shared.txt", "main\n", in: disk.repo())
        try await disk.commitAll("main", in: disk.repo())
        _ = try? await disk.git("rebase", "main", in: workspace.path)
        await project.refreshGit()
        #expect(workspace.branch == nil && workspace.stoppedOperation?.isRebase == true)
        let path = Self.path(workspace.path)
        let root = Self.path(project.project.root)

        pin(
            await fixture.info(of: try fixture.agent(in: workspace)),
            #"{"parent":"main","parent_branch":"main","path":"\#(path)","ports":\#(try Self.ports(workspace)),"#
                + #""project":"repo","project_root":"\#(root)","workspace":"search","#
                + #""workspace_key":"\#(workspace.folderName.replacing("-", with: "_"))"}"#
        )
    }

    @Test("An agent's copy made from a workspace and an outside worktree: no key, no ports, their parents")
    func otherWorktrees() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "search")
        let copy = try await disk.addClaudeCopy("helper", base: "feature/search", in: workspace.path)
        try disk.write("wip.txt", "wip\n", in: copy)
        let outside = disk.base.appending(path: "outside", directoryHint: .isDirectory)
        let outsidePath = outside.path(percentEncoded: false)
        try await disk.git("worktree", "add", "--quiet", "-b", "outside", outsidePath, in: disk.repo())
        await project.refreshGit()
        let copyModel = try #require(project.agentWorktrees(of: workspace).first)
        let outsideModel = try #require(project.externalWorktrees.first)
        let root = Self.path(project.project.root)

        pin(
            await fixture.info(of: try fixture.newAgent(at: copyModel.path)),
            #"{"branch":"worktree-helper","parent":"search","parent_branch":"feature/search","#
                + #""path":"\#(Self.path(copy))","project":"repo","project_root":"\#(root)","workspace":"helper"}"#
        )
        pin(
            await fixture.info(of: try fixture.newAgent(at: outsideModel.path)),
            #"{"branch":"outside","parent":"main","parent_branch":"main","path":"\#(Self.path(outside))","#
                + #""project":"repo","project_root":"\#(root)","workspace":"outside"}"#
        )
    }

    // MARK: - A folder of several repositories

    /// Makes the workspace `name` of `projects` through the agent's tool and waits until its agent starts.
    private func group(_ fixture: Fixture, _ name: String, projects: [String]) async throws
        -> (model: WorkspaceModel, group: WorkspaceGroup)
    {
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
        return (model, try #require(fixture.project.groups.workspaceGroup(of: model)))
    }

    private func folder() async throws -> Fixture {
        try await fixture(repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"], folder: "ivroshe")
    }

    @Test("The main checkout of a folder of several repositories lists each project with its branch")
    func folderMain() async throws {
        let fixture = try await folder()
        let root = Self.path(fixture.project.project.root)
        let api = Self.path(fixture.disk.repo("ivroshe/api"))
        let docs = Self.path(fixture.disk.repo("ivroshe/docs"))
        let web = Self.path(fixture.disk.repo("ivroshe/web"))

        pin(
            await fixture.info(),
            #"{"path":"\#(root)","project":"ivroshe","project_root":"\#(root)","projects":[{"branch":"main","#
                + #""path":"\#(api)","project":"api"},{"branch":"main","path":"\#(docs)","project":"docs"},"#
                + #"{"branch":"main","path":"\#(web)","project":"web"}],"workspace":"main"}"#
        )
    }

    @Test("A workspace of several repositories: its projects with each one's branch, the rest read-only, its ports")
    func folderWorkspace() async throws {
        let fixture = try await folder()
        let (model, group) = try await group(fixture, "form", projects: ["api", "web"])
        let api = try #require(group.member(of: fixture.disk.repo("ivroshe/api")))
        let web = try #require(group.member(of: fixture.disk.repo("ivroshe/web")))
        try await fixture.disk.git("checkout", "--quiet", "-b", "feature/form-api", in: api.worktree)
        for member in fixture.project.members { await member.refreshGit() }
        let root = Self.path(fixture.project.project.root)
        let docs = Self.path(fixture.disk.repo("ivroshe/docs"))

        pin(
            await fixture.info(of: try fixture.agent(in: model)),
            #"{"branch":"feature/form","parent":"main","path":"\#(Self.path(group.folder))","#
                + #""ports":\#(try Self.ports(model)),"project":"ivroshe","project_root":"\#(root)","#
                + #""projects":[{"base":"main","branch":"feature/form-api","path":"\#(Self.path(api.worktree))","#
                + #""project":"api"},{"base":"main","branch":"feature/form","path":"\#(Self.path(web.worktree))","#
                + #""project":"web"}],"read_only":[{"path":"\#(docs)","project":"docs"}],"workspace":"form","#
                + #""workspace_key":"\#(group.folder.lastPathComponent.replacing("-", with: "_"))"}"#
        )
    }
}
