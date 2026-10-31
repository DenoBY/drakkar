import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// The agent of a workspace of a folder of several repositories: where it runs, what it reads and edits,
/// and its subagents' copies, made by the real `worktree-create` script.
@MainActor
@Suite("Agent in a workspace of several repositories", .serialized)
struct GroupAgentTests {
    static let session = "5b2c7a10-3f4e-4d6a-9a8b-2c1d0e9f8a7b"

    struct Fixture {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let group: WorkspaceGroup
        let model: WorkspaceModel
        let tab: TabModel
        let agent: String
    }

    /// `ivroshe` without git holding `api`, `web` and `docs`, and its workspace `ws-1` of `api` and `web` with a
    /// shell tab whose pane reports as the workspace's agent.
    func fixture(serviceRunner: (any ProcessRunner)? = nil) async throws -> Fixture {
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"],
            serviceRunner: serviceRunner
        )
        await disk.app.start(launchDirectory: nil)
        try disk.write("compose.yml", "services: {}\n", in: disk.repo("ivroshe"))
        let root = await disk.open(disk.repo("ivroshe"))
        await root.newWorkspace(request(disk, ["api", "web"], branch: "login"))
        #expect(root.workspaceError == nil)
        let group = try #require(disk.app.workspaceGroups.first)
        let model = try #require(root.workspaces.first { $0.groupID == group.id })
        let tab = try #require(root.tabs(for: model).first)
        let agent = try #require(tab.orderedPanes.first?.agentID)
        return Fixture(disk: disk, root: root, group: group, model: model, tab: tab, agent: agent)
    }

    func request(_ disk: DiskWorkspaces, _ names: [String], branch: String) -> NewWorkspaceRequest {
        NewWorkspaceRequest(
            branchType: "feature",
            branchName: branch,
            agent: .shell,
            projects: names.map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
        )
    }

    func send(_ fixture: Fixture, _ name: ClaudeHookEvent.Name, subagent: String? = nil, cwd: URL? = nil) {
        fixture.disk.app.handle(
            ClaudeHookEvent(name: name, sessionID: Self.session, agentID: fixture.agent, subagentID: subagent, cwd: cwd)
        )
    }

    /// Runs the `worktree-create` script as the workspace's agent does, in its folder, and returns the copy.
    func makeCopy(_ fixture: Fixture, name: String) async throws -> URL {
        let scripts = try WorktreeHooks.write(
            in: AppSupportFolder(url: fixture.disk.base.appending(path: "support", directoryHint: .isDirectory))
        )
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": Self.session, "cwd": fixture.group.folder.path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": name,
        ])
        let made = try await fixture.disk.runner.run(
            ProcessRequest(
                executable: scripts.create.path(percentEncoded: false),
                environment: fixture.root.workspaceEnvironment(of: fixture.tab),
                input: input,
                timeout: .seconds(30)
            )
        )
        #expect(made.succeeded, "\(made.stderrText)")
        return URL(
            filePath: made.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines),
            directoryHint: .isDirectory
        )
    }

    /// Reads every repository of the folder again, the projects first.
    func refresh(_ fixture: Fixture) async {
        for store in fixture.root.members + [fixture.root] { await store.refreshGit() }
    }

    /// Waits until no store has removal checks pending, so "kept" is a result and not a race.
    func settled(_ fixture: Fixture) async -> Bool {
        await eventuallyOnDisk {
            (fixture.root.members + [fixture.root]).allSatisfy { $0.subagentCheckTask == nil && $0.refreshTask == nil }
        }
    }

    @Test(
        "The workspace's tab runs in its folder with its block of ports, its projects, its copies' folder and the projects left out to read"
    )
    func launch() async throws {
        let fixture = try await fixture()
        let (root, group, tab) = (fixture.root, fixture.group, fixture.tab)
        #expect(PathKey.normalized(tab.workspacePath) == PathKey.normalized(group.folder))
        let environment = root.workspaceEnvironment(of: tab)
        #expect(environment[WorkspaceEnvironment.group] == WorkspaceEnvironment.path(of: group.folder))
        #expect(environment[WorkspaceEnvironment.workspace] == "ws-1")
        #expect(environment[WorkspaceEnvironment.agentWorktrees]?.hasSuffix("/agents/ws-1") == true)
        // The folder's panes get the whole block, ten ports for each project of the folder, and its projects.
        let block = try #require(fixture.model.ports)
        #expect(block.count == 30)
        #expect(environment[WorkspaceEnvironment.port] == String(block.base))
        #expect(environment[WorkspaceEnvironment.portCount] == "30")
        #expect(environment[WorkspaceEnvironment.groupPortBase] == String(block.base))
        #expect(environment[WorkspaceEnvironment.projects] == "api\nweb")
        let docs = fixture.disk.repo("ivroshe/docs")
        #expect(root.additionalDirectories(of: tab).map(PathKey.normalized) == [PathKey.normalized(docs)])

        let context = try #require(
            await fixture.disk.app.sessionStartContext(forAgent: fixture.agent, event: .sessionStart)
        )
        // Named as the sidebar names it, by its branch; the folder `ws-1` is told by its path.
        #expect(fixture.model.name == "login")
        #expect(fixture.model.name == root.toolName(of: fixture.model))
        let place = WorkspaceEnvironment.path(of: group.folder)
        #expect(
            context.contains("This is workspace login of ivroshe, a folder of several git repositories, at \(place).")
        )
        #expect(!context.contains("workspace ws-1"))
        let broker = AgentWorkspaceBroker(app: fixture.disk.app)
        let instructions = try #require(await broker.instructions(forAgent: fixture.agent))
        #expect(
            instructions.contains("in workspace login of project ivroshe on branch feature/login"),
            "\(instructions)"
        )
        let info = await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: fixture.agent)
        let facts = try JSONSerialization.jsonObject(with: Data(info.text.utf8)) as? [String: Any]
        #expect(facts?["workspace"] as? String == "login")
        #expect(context.contains("branch feature/login"))
        let api = try #require(group.member(of: fixture.disk.repo("ivroshe/api")))
        #expect(context.contains("api at \(WorkspaceEnvironment.path(of: api.worktree))"))
        #expect(context.contains("docs at \(WorkspaceEnvironment.path(of: docs))"))
        #expect(context.contains("add_workspace_project"))
        #expect(context.contains("merge that branch in each project where it has commits"))
        // A subagent learns its own place from its copy.
        #expect(await fixture.disk.app.sessionStartContext(forAgent: fixture.agent, event: .subagentStart) == nil)
    }

    @Test("The agent edits its folder and projects; a project left out, the root and another workspace are read-only")
    func editScope() async throws {
        let fixture = try await fixture()
        let (disk, root, group) = (fixture.disk, fixture.root, fixture.group)
        await root.newWorkspace(request(disk, ["web", "docs"], branch: "other"))
        let other = try #require(disk.app.workspaceGroups.first { $0.id != group.id })
        let scope = try #require(disk.app.editScope(ofAgent: fixture.agent))
        let folders = Set(scope.folders.map(PathKey.normalized))
        #expect(folders.contains(PathKey.normalized(group.folder)))
        #expect(folders.isSuperset(of: group.members.map { PathKey.normalized($0.worktree) }))
        let docs = disk.repo("ivroshe/docs")
        #expect(scope.projectsLeftOut.map(PathKey.normalized) == [PathKey.normalized(docs)])
        let readOnly = Set(scope.readOnly.map(PathKey.normalized))
        #expect(readOnly.contains(PathKey.normalized(root.main.path)))
        #expect(readOnly.contains(PathKey.normalized(docs)))
        #expect(readOnly.contains(PathKey.normalized(other.folder)))
        #expect(readOnly.isDisjoint(with: folders))
        let refusal = scope.refusal(of: docs.appending(path: "README.md").path(percentEncoded: false), inProject: docs)
        #expect(refusal.contains("is in project docs, which workspace"))
        #expect(refusal.contains("add_workspace_project"))
        // The root has no git: its files are links to one original.
        #expect(scope.sharedRoot.map { PathKey.normalized($0.root) } == PathKey.normalized(root.main.path))
        #expect(scope.sharedRoot?.projects.count == 3)
    }

    @Test("A subagent's copy holds every project, shows once under the workspace, and goes whole once all are merged")
    func subagentCopy() async throws {
        let fixture = try await fixture()
        let (disk, root, group) = (fixture.disk, fixture.root, fixture.group)
        send(fixture, .sessionStart)
        send(fixture, .subagentStart, subagent: "g1")
        // A file of the folder's own, such as its copy of the root's notes, is the workspace's: edits land there.
        try disk.write("plan.md", "plan\n", in: fixture.model.path)
        let copy = try await makeCopy(fixture, name: "agent-g1")
        #expect(RootFileLinks.isLink("plan.md", in: copy, root: fixture.model.path))
        #expect(RootFileLinks.isLink("compose.yml", in: copy, root: disk.repo("ivroshe")))
        let environment = root.workspaceEnvironment(of: fixture.tab)
        #expect(
            WorkspaceEnvironment.path(of: copy) == (environment[WorkspaceEnvironment.agentWorktrees] ?? "")
                + "/agent-g1"
        )
        await refresh(fixture)
        let rows = root.agentWorktrees(under: fixture.model.path, tab: nil)
        #expect(rows.map(\.name) == ["agent-g1"])

        let web = copy.appending(path: "web", directoryHint: .isDirectory)
        try disk.write("feature.txt", "done\n", in: web)
        try await disk.commitAll("subagent work", in: web)
        await refresh(fixture)
        send(fixture, .subagentStop, subagent: "g1")
        #expect(await settled(fixture))
        // The work in web keeps api's clean copy too.
        #expect(disk.exists(copy.appending(path: "api/shared.txt")))
        #expect(disk.exists(web.appending(path: "feature.txt")))

        let member = try #require(group.member(of: disk.repo("ivroshe/web")))
        try await disk.git("merge", "--quiet", "--no-edit", "drakkar/agent-g1", in: member.worktree)
        await refresh(fixture)
        #expect(await eventuallyOnDisk { !disk.exists(copy) })
        #expect(await settled(fixture))
        for name in ["api", "web"] {
            #expect(try await disk.git("branch", "--list", "drakkar/agent-g1", in: disk.repo("ivroshe/\(name)")) == "")
        }
        #expect(disk.exists(disk.repo("ivroshe").appending(path: "compose.yml")))
    }

    @Test("A clean copy no store has listed yet goes when its subagent stops in it")
    func unlistedCopyGoesOnStop() async throws {
        let fixture = try await fixture()
        send(fixture, .sessionStart)
        send(fixture, .subagentStart, subagent: "g2")
        let copy = try await makeCopy(fixture, name: "agent-g2")
        send(fixture, .subagentStop, subagent: "g2", cwd: copy)
        #expect(await eventuallyOnDisk { !fixture.disk.exists(copy) })
        #expect(await settled(fixture))
    }

    @Test("A subagent back in a clean copy while one of its projects goes keeps the projects not gone yet")
    func subagentBackKeepsTheRest() async throws {
        let runner = SteppingInRunner(environment: DiskWorkspaces.environment)
        let fixture = try await fixture(serviceRunner: runner)
        send(fixture, .sessionStart)
        send(fixture, .subagentStart, subagent: "g4")
        let copy = try await makeCopy(fixture, name: "agent-g4")
        await refresh(fixture)
        let (app, agent, session) = (fixture.disk.app, fixture.agent, Self.session)
        let inside = "/" + copy.lastPathComponent + "/"
        runner.stepIn(
            before: { _, arguments in
                arguments.starts(with: ["worktree", "remove"]) && arguments.contains { $0.contains(inside) }
            },
            step: { _ in
                await MainActor.run {
                    app.handle(
                        ClaudeHookEvent(
                            name: .subagentStart,
                            sessionID: session,
                            agentID: agent,
                            subagentID: "g4",
                            cwd: nil
                        )
                    )
                }
            }
        )

        send(fixture, .subagentStop, subagent: "g4", cwd: copy)

        #expect(await eventuallyOnDisk { ["api", "web"].contains { !fixture.disk.exists(copy.appending(path: $0)) } })
        #expect(await settled(fixture))
        #expect(["api", "web"].contains { fixture.disk.exists(copy.appending(path: "\($0)/shared.txt")) })
    }
}
