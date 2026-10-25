import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Agent workspace broker")
@MainActor
struct AgentWorkspaceBrokerTests {
    private static let frontRoot = URL(filePath: "/projects/frontend/", directoryHint: .isDirectory)
    private static let frontTree = URL(filePath: "/links/ws-3/frontend/", directoryHint: .isDirectory)

    /// The broker of a harness with workspace `ws-3` linked to a frontend worktree, and a shell pane there.
    private struct Setup {
        let harness: Harness
        let broker: AgentWorkspaceBroker
        /// The pane in `ws-3`.
        let agent: String
    }

    private func open() async -> Setup {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await harness.open()
        harness.store.links = [
            WorkspaceLink(
                name: "ws-3",
                branch: "feature/auth",
                primary: harness.root,
                members: [
                    WorkspaceLink.Member(projectRoot: harness.root, worktree: project.workspaces[0].path, base: "main"),
                    WorkspaceLink.Member(projectRoot: Self.frontRoot, worktree: Self.frontTree, base: "develop"),
                ]
            )
        ]
        let pane = project.addTab(in: project.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        return Setup(harness: harness, broker: AgentWorkspaceBroker(app: harness.store), agent: pane?.agentID ?? "")
    }

    @Test("workspace_info tells the caller's workspace, its key and the linked repository")
    func workspaceInfo() async throws {
        let setup = await open()
        let (broker, agent) = (setup.broker, setup.agent)
        defer { withExtendedLifetime(setup.harness) {} }
        let result = await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: agent)
        #expect(!result.isError)
        let info = try JSONDecoder().decode(LSPAny.self, from: Data(result.text.utf8))
        #expect(info["workspace"] == "ws-3")
        #expect(info["workspace_key"] == "ws_3")
        #expect(info["linked"] == [["project": "frontend", "path": "/links/ws-3/frontend", "base": "develop"]])
    }

    @Test("workspace_info and the instructions give the workspace's ports")
    func ports() async throws {
        let setup = await open()
        let (broker, agent) = (setup.broker, setup.agent)
        let workspace = try #require(setup.harness.store.projects.first?.workspaces.first)
        #expect(await eventually { workspace.ports != nil })
        let ports = try #require(workspace.ports)
        let result = await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: agent)
        let info = try JSONDecoder().decode(LSPAny.self, from: Data(result.text.utf8))
        #expect(info["ports"]?["base"]?.intValue == ports.base)
        #expect(await broker.instructions(forAgent: agent)?.contains("Its ports are \(ports.label)") == true)
    }

    @Test("Instructions name the caller's workspace; an unknown pane gets none and only error results")
    func unknownAgent() async {
        let setup = await open()
        let (broker, agent) = (setup.broker, setup.agent)
        defer { withExtendedLifetime(setup.harness) {} }
        #expect(await broker.instructions(forAgent: agent)?.contains("in workspace ws-3 of project") == true)
        #expect(await broker.instructions(forAgent: "stranger") == nil)
        #expect(await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: "stranger").isError)
    }

    @Test("A workspace's agent may edit its folder and the linked one; the main checkout's agent is not limited")
    func editScope() async throws {
        let setup = await open()
        let (broker, agent, store) = (setup.broker, setup.agent, setup.harness.store)
        defer { withExtendedLifetime(setup.harness) {} }
        let project = try #require(store.projects.first)
        let folder = project.workspaces[0].path
        let own = "\(WorkspaceEnvironment.path(of: folder)), /links/ws-3/frontend"

        let instructions = try #require(await broker.instructions(forAgent: agent))
        let rule = "Edit only files in \(own); the main checkout and other workspaces are read-only"
        #expect(instructions.contains(rule))
        let scope = try #require(store.editScope(ofAgent: agent))
        #expect(scope.name == "ws-3")
        #expect(scope.folders == [folder, Self.frontTree])
        #expect(scope.readOnly == [project.main.path, Self.frontRoot])

        let main = project.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        let mainAgent = try #require(main?.agentID)
        #expect(store.editScope(ofAgent: mainAgent) == nil)
        let mainInstructions = try #require(await broker.instructions(forAgent: mainAgent))
        #expect(!mainInstructions.contains("Edit only"))
        #expect(!mainInstructions.contains("synced files"))
        #expect(store.editScope(ofAgent: "stranger") == nil)
    }

    @Test("The instructions of a workspace's agent tell of the full setup only when it is set and allowed; not main's")
    func fullSetupLine() async throws {
        let setup = await open()
        let (broker, agent, store) = (setup.broker, setup.agent, setup.harness.store)
        let project = try #require(store.projects.first)
        let line =
            "This workspace is set up light; the project's full setup (make db, make seed) brings it to the "
            + "full stand — run it with run_workspace_setup full: true only when the user asks."
        #expect(await broker.instructions(forAgent: agent)?.contains("set up light") == false)

        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: nil,
                teardown: nil,
                fullSetup: "make db\nmake seed",
                waiting: [.fullSetup]
            )
        }
        #expect(await broker.instructions(forAgent: agent)?.contains("set up light") == false)

        project.updatePreferences { entry in
            entry.pendingCommands = nil
            entry.fullSetupCommand = "make db\nmake seed"
        }
        var instructions = try #require(await broker.instructions(forAgent: agent))
        #expect(instructions.contains(line))
        #expect(!instructions.contains("last ran"))
        let main = project.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        #expect(await broker.instructions(forAgent: try #require(main?.agentID))?.contains("set up light") == false)

        let workspace = project.workspaces[0]
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        let run = WorkspaceCommandRun(
            command: "make db",
            started: started,
            duration: 2,
            result: .failed(status: 1),
            output: ""
        )
        project.services.workspaceRuns.record(run, as: .fullSetup, in: PathKey.normalized(workspace.path))
        instructions = try #require(await broker.instructions(forAgent: agent))
        let when = started.formatted(Date.ISO8601FormatStyle(timeZone: .current))
        #expect(instructions.contains("The full setup last ran here at \(when): failed with exit status 1."))

        let result = await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: agent)
        let info = try JSONDecoder().decode(LSPAny.self, from: Data(result.text.utf8))
        #expect(info["full_setup"]?["command"] == "make db\nmake seed")
        #expect(info["full_setup"]?["last_run"]?["exit_status"]?.intValue == 1)
    }

    @Test("create_workspaces without tasks answers with an error result")
    func noTasks() async {
        let setup = await open()
        let (broker, agent) = (setup.broker, setup.agent)
        defer { withExtendedLifetime(setup.harness) {} }
        #expect(await broker.call(tool: DrakkarMCPTools.createWorkspaces, arguments: [:], agentID: agent).isError)
        #expect(await broker.tools().map(\.name).contains(DrakkarMCPTools.createWorkspaces))
    }
}
