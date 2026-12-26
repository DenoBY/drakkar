import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// One catalog of Drakkar's tools for the agents of every machine (`AgentToolCatalog`): what `/mcp` lists a server's
/// agents and `agent.toolList` this Mac's window, with the instructions each gets.
@Suite("The tools and instructions of an agent")
struct AgentToolCatalogTests {
    private static let roles: [HostEngine.Role] = [.server, .userMac]

    /// The tools every project's agent has, in their one order, before the automation and connection tools.
    private static let projectTools = [
        "create_workspaces", "list_workspaces", "workspace_status", "workspace_info", "merge_workspace",
        "delete_workspace", "add_workspace_project", "message_workspace", "flows_list", "flow_get", "flow_file_save",
        "flow_file_delete", "flow_save", "flow_group_save", "save_workspace_settings", "workspace_settings",
        "run_workspace_setup", "try_workspace_setup", "workspace_setup_guide", "backlog_list", "backlog_get",
        "backlog_add", "backlog_update", "backlog_delete",
    ]

    private static let automationTools = [
        "automation_save", "automation_list", "automation_run", "automation_result", "automation_runs",
        "automation_guide",
    ]

    /// The connection tools the agents of a machine of `role` have: a server changes none.
    private static func connectionTools(_ role: HostEngine.Role) -> [String] {
        role == .server
            ? ["connection_list", "connection_call"]
            : ["connection_save", "connection_list", "connection_delete", "connection_call"]
    }

    /// A machine of `role` with automations and the secret `FREE`, bound to no project.
    private static func machine(_ role: HostEngine.Role, projects: [String: String?] = [:]) async throws
        -> (server: ToolServer, temp: TempFolder)
    {
        let temp = try TempFolder()
        let parts = AutomationMoveTests.Machine.parts(
            folder: try temp.folder("support"),
            trash: try temp.folder("trash")
        )
        let server = try await ToolServer(
            projects: projects,
            role: role,
            book: MemoryConnectionsBook([Connection(name: "FREE", kind: .secret)]),
            automations: parts
        )
        return (server, temp)
    }

    /// What the agent of `agentID` gets on a machine of `role`: from `/mcp` on a server, from the window on the Mac.
    private static func list(_ agentID: String, on server: ToolServer, _ role: HostEngine.Role) async throws
        -> AgentToolList
    {
        guard role == .userMac else { return await server.engine.toolList(forAgent: agentID, agent: .claude) }
        let params = AgentToolListParams(agentID: agentID, agent: .claude, caller: .pane(branchTypes: ["feature"]))
        return try await server.client.agentToolList(params)
    }

    @Test("A project's agent has the tools of its machine in one order, and is told where it runs", arguments: roles)
    func mainCheckout(role: HostEngine.Role) async throws {
        let (server, temp) = try await Self.machine(role)
        defer { _ = temp }
        let listed = try await Self.list("main", on: server, role)
        #expect(
            listed.tools.map(\.name) == Self.projectTools + Self.automationTools + Self.connectionTools(role),
            "\(listed.tools.map(\.name))"
        )
        let save = try #require(listed.tools.first { $0.name == AutomationMCPTools.automationSave })
        #expect(BacklogToolAnswers.text(of: save.inputSchema).contains(role.machine.asleep))
        let instructions = try #require(listed.instructions)
        #expect(instructions.hasPrefix("You are running inside Drakkar, in the main checkout (main) of project shop"))
        #expect(instructions.contains(WorkspaceToolInstructions.automationGuideLine))
        #expect(!instructions.contains("set up light"))
        #expect(instructions.hasSuffix(WorkspaceToolInstructions.workspacesLine) && !instructions.contains("FREE"))
        await server.finish()
    }

    @Test("A server whose disk refuses the folder of its automations has neither their tools nor their calls")
    func refusedFolder() async throws {
        let engine = HostEngine.serverForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: InProcessHost.systemPlatform,
            storage: .inMemory,
            adapters: HostAgentAdapters(
                [ClaudeHostAdapter(folders: InProcessHost.noClaude)],
                registry: AgentRegistry([])
            ),
            refusesFolders: true
        )
        let names = await engine.toolCatalog.projectTools(branchTypes: [], agent: .claude, workspaceTools: true)
            .map(\.name)
        #expect(names.contains("connection_list"))
        #expect(!names.contains { Self.automationTools.contains($0) })
        await #expect(throws: HostError.refused(.notOnThisMachine)) {
            try await engine.launches.sessions.launch(
                item: UUID(),
                start: .resume(sessionID: "s"),
                agentID: UUID().uuidString
            )
        }
    }

    @Test("A pane the engine has not placed gets nothing", arguments: roles)
    func unknownPane(role: HostEngine.Role) async throws {
        let (server, temp) = try await Self.machine(role)
        defer { _ = temp }
        #expect(try await Self.list("stranger", on: server, role) == .none)
        await server.finish()
    }

    @Test(
        "The agent of Scratch has what its machine answers it, and is told so in the machine's words",
        arguments: roles
    )
    func scratch(role: HostEngine.Role) async throws {
        let (server, temp) = try await Self.machine(role)
        defer { _ = temp }
        let listed: AgentToolList
        if role == .server {
            await server.engine.placeInScratch("scratch")
            listed = await server.engine.toolList(forAgent: "scratch", agent: .claude)
        } else {
            let projects = [ListedProject(name: "shop", root: server.repository.path(percentEncoded: false))]
            listed = try await server.client.agentToolList(
                AgentToolListParams(agentID: "scratch", agent: .claude, caller: .scratch(projects: projects))
            )
        }
        let projectTools = [
            "flows_list", "flow_get", "flow_file_save", "flow_file_delete", "flow_save", "flow_group_save",
            "backlog_list",
            "backlog_get", "backlog_add", "backlog_update", "backlog_delete",
        ]
        let expected =
            role == .server
            ? Self.connectionTools(role) : projectTools + Self.automationTools + Self.connectionTools(role)
        #expect(listed.tools.map(\.name) == expected, "\(listed.tools.map(\.name))")
        let instructions = try #require(listed.instructions)
        let away = "You are running inside Drakkar, in Scratch: away from any project"
        #expect(instructions.hasPrefix(away), "\(instructions)")
        if role == .server {
            #expect(instructions.contains("Drakkar's tools reach the connections of this server."), "\(instructions)")
            #expect(!instructions.contains(WorkspaceToolInstructions.automationGuideLine))
        } else {
            #expect(instructions.contains("all the automations of this Mac"), "\(instructions)")
            #expect(instructions.contains("The projects: shop."), "\(instructions)")
        }
        #expect(instructions.contains("- FREE (secret, in your environment)"), "\(instructions)")
        await server.finish()
    }

    @Test("A window's word that a placed pane is its Scratch's agent gets nothing")
    func placedPaneIsNoScratch() async throws {
        let (server, temp) = try await Self.machine(.userMac)
        defer { _ = temp }
        let listed = try await server.client.agentToolList(
            AgentToolListParams(agentID: "main", agent: .claude, caller: .scratch(projects: []))
        )
        #expect(listed == .none)
        await server.finish()
    }

    @Test("The agent of Scratch calling a tool of workspaces is told why, one of no machine's that it has none")
    func scratchRefusals() async throws {
        let (server, temp) = try await Self.machine(.server)
        defer { _ = temp }
        await server.engine.placeInScratch("scratch")
        let workspaces = await server.call(DrakkarMCPTools.listWorkspaces, as: "scratch")
        #expect(workspaces.isError && workspaces.text == DrakkarMCPTools.notInScratch(DrakkarMCPTools.listWorkspaces))
        let backlog = await server.call(BacklogMCPTools.backlogList, as: "scratch")
        #expect(backlog.isError && backlog.text == DrakkarMCPTools.noTool(BacklogMCPTools.backlogList))
        await server.finish()
    }

    @Test("A folder of several repositories: its main checkout names each project, a workspace its own and the rest")
    func folderOfSeveral() async throws {
        let (server, temp) = try await Self.machine(.server, projects: ["api": nil, "web": nil])
        defer { _ = temp }
        let api = server.repository.appending(path: "api", directoryHint: .isDirectory)
        let web = server.repository.appending(path: "web", directoryHint: .isDirectory)
        try await server.tell(also: [ProjectPreferences(root: api), ProjectPreferences(root: web)])
        let main = try #require(await server.engine.toolList(forAgent: "main", agent: .claude).instructions)
        let apiPath = WorkspaceEnvironment.path(of: api)
        let webPath = WorkspaceEnvironment.path(of: web)
        #expect(
            main.contains(
                "This project is a folder of several git repositories, a project each: api in \(apiPath) and web in "
                    + "\(webPath)."
            ),
            "\(main)"
        )
        let made = await server.create(#"[{"task":"Add the endpoint.","name":"endpoint","projects":["api"]}]"#)
        #expect(!made.isError, "\(made.text)")
        let group = try #require(await eventuallyRead { await server.engine.groups.load().first })
        _ = try await server.client.call(
            .agentPlace,
            AgentPlacement(
                agentID: "pane-group",
                workspace: AgentWorkspace(
                    project: server.repository.path(percentEncoded: false),
                    folder: group.folder.path(percentEncoded: false)
                )
            )
        )
        let own = WorkspaceEnvironment.path(of: group.members[0].worktree)
        let fromMCP = try #require(await server.engine.toolList(forAgent: "pane-group", agent: .claude).instructions)
        #expect(fromMCP.contains("This workspace holds projects api in \(own)"), "\(fromMCP)")
        #expect(fromMCP.contains("read them in place: web in \(webPath)."), "\(fromMCP)")
        // The window asks the same of the same engine.
        let fromWindow = try await server.client.agentToolList(
            AgentToolListParams(agentID: "pane-group", agent: .claude, caller: .pane(branchTypes: ["feature", "fix"]))
        )
        #expect(fromWindow.instructions == fromMCP)
        await server.finish()
    }
}
