import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Agent workspace broker")
@MainActor
struct AgentWorkspaceBrokerTests {
    /// The broker of a harness with workspace `ws-3` and a shell pane there.
    private struct Setup {
        let harness: Harness
        let broker: AgentWorkspaceBroker
        /// The pane in `ws-3`.
        let agent: String

        /// What Drakkar's MCP server tells the agent of the pane `agentID`.
        func instructions(_ agentID: String) async -> String? {
            await harness.store.toolList(forAgent: agentID).instructions
        }
    }

    /// - Parameter hostKeeps: Keeps the preferences and the last runs on this Mac's host, which reads them for
    ///   `workspace_info`, as the app does.
    /// - Returns: The harness, its broker and the pane in `ws-3`.
    private func open(hostKeeps: Bool = false) async -> Setup {
        let harness = Harness(
            repository: FakeRepository(workspaces: ["ws-3"]),
            hostPreferences: hostKeeps,
            hostRunLog: hostKeeps
        )
        let project = await harness.open()
        let pane = project.tabState.addTab(in: project.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        return Setup(harness: harness, broker: AgentWorkspaceBroker(app: harness.store), agent: pane?.agentID ?? "")
    }

    @Test("workspace_info tells the caller's workspace and its key")
    func workspaceInfo() async throws {
        let setup = await open()
        let (broker, agent) = (setup.broker, setup.agent)
        defer { withExtendedLifetime(setup.harness) {} }
        let result = await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: agent)
        #expect(!result.isError)
        let info = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
        #expect(info["workspace"] == "ws-3")
        #expect(info["workspace_key"] == "ws_3")
    }

    @Test("Instructions name the caller's workspace; an unknown pane gets none and only error results")
    func unknownAgent() async {
        let setup = await open()
        let (broker, agent) = (setup.broker, setup.agent)
        defer { withExtendedLifetime(setup.harness) {} }
        #expect(await setup.instructions(agent)?.contains("in workspace ws-3 of project") == true)
        #expect(await setup.instructions("stranger") == nil)
        #expect(await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: "stranger").isError)
    }

    @Test("A workspace's agent is told to edit only its folder; the main checkout's agent is not limited")
    func editRule() async throws {
        let setup = await open()
        let (agent, store) = (setup.agent, setup.harness.store)
        defer { withExtendedLifetime(setup.harness) {} }
        let project = try #require(store.appWindows.projects.first)
        let folder = project.workspaces[0].path
        let own = WorkspaceEnvironment.path(of: folder)

        let instructions = try #require(await setup.instructions(agent))
        let rule = "Edit only files in \(own); the main checkout and other workspaces are read-only"
        #expect(instructions.contains(rule))

        let main = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        let mainAgent = try #require(main?.agentID)
        let mainInstructions = try #require(await setup.instructions(mainAgent))
        #expect(!mainInstructions.contains("Edit only"))
        #expect(!mainInstructions.contains("synced files"))
    }

    @Test("The instructions of a workspace's agent tell of the full setup only when it is set and allowed; not main's")
    func fullSetupLine() async throws {
        let setup = await open(hostKeeps: true)
        let (broker, agent, store) = (setup.broker, setup.agent, setup.harness.store)
        let project = try #require(store.appWindows.projects.first)
        let line =
            "This workspace is set up light; the project's full setup (make db, make seed) brings it to the "
            + "full stand — run it with run_workspace_setup full: true only when the user asks."
        #expect(await setup.instructions(agent)?.contains("set up light") == false)

        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: nil,
                teardown: nil,
                fullSetup: "make db\nmake seed",
                waiting: [.fullSetup]
            )
        }
        #expect(await setup.instructions(agent)?.contains("set up light") == false)

        project.updatePreferences { entry in
            entry.pendingCommands = nil
            entry.fullSetupCommand = "make db\nmake seed"
        }
        var instructions = try #require(await setup.instructions(agent))
        #expect(instructions.contains(line))
        #expect(!instructions.contains("last ran"))
        let main = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        #expect(await setup.instructions(try #require(main?.agentID))?.contains("set up light") == false)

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
        instructions = try #require(await setup.instructions(agent))
        let when = started.formatted(Date.ISO8601FormatStyle(timeZone: .current))
        #expect(instructions.contains("The full setup last ran here at \(when): failed with exit status 1."))

        let result = await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: agent)
        let info = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
        #expect(info["full_setup"]?["command"] == "make db\nmake seed")
        #expect(info["full_setup"]?["last_run"]?["exit_status"]?.intValue == 1)
    }

    @Test("create_workspaces without tasks answers with an error result")
    func noTasks() async {
        let setup = await open()
        let (broker, agent) = (setup.broker, setup.agent)
        defer { withExtendedLifetime(setup.harness) {} }
        #expect(await broker.call(tool: DrakkarMCPTools.createWorkspaces, arguments: [:], agentID: agent).isError)
        let names = await setup.harness.store.toolList(forAgent: agent).tools.map(\.name)
        #expect(names.contains(DrakkarMCPTools.createWorkspaces))
    }
}
