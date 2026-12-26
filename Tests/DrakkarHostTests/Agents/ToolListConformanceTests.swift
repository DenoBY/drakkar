import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// What a server's `/mcp` lists its agents and tells them where they run (`AgentToolCatalog`): the same tools in the
/// same order, and the same instructions, on every host.
extension HostSuites.HostConformanceTests {
    /// Runs `body` with a host of `kind` that is a server, as its daemon makes it: with the copy of the Mac's
    /// connections and the machine's automations.
    private func withServerHost(_ kind: HostKind, _ body: (any HostUnderTest) async throws -> Void) async throws {
        switch kind {
        case .inProcess:
            let temp = try TempFolder()
            let host = InProcessHost(
                role: .server,
                connections: ConnectionStore(folder: try temp.folder(ConnectionStore.folderName), log: .silent),
                automations: AutomationMoveTests.Machine.parts(
                    folder: try temp.folder("support"),
                    trash: try temp.folder("trash")
                )
            )
            try await body(host)
        case .linuxStdio:
            try await kind.withFreshHost { host, _ in try await body(host) }
        }
    }

    /// The JSON-RPC answer `body` of Drakkar's MCP server.
    private static func mcpResult(_ body: String) throws -> JSONValue {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(body.utf8))
        return try #require(json["result"], "\(body)")
    }

    @Test(arguments: HostKind.allCases)
    func aServersAgentGetsOneListAndOneInstructionsOnEveryHost(kind: HostKind) async throws {
        try await withServerHost(kind) { host in
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let fixture = try await repository(with: HostGitClient(client: client), on: host)
            let project = fixture.repository.path(percentEncoded: false)
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(agentID: "pane-main", workspace: AgentWorkspace(project: project, folder: project))
            )
            await client.disconnect()

            let initialize =
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
            let started = try Self.mcpResult(try await postMCP(initialize, agent: "pane-main", to: host))
            let folder = WorkspaceEnvironment.path(of: fixture.repository)
            let name = fixture.repository.lastPathComponent
            let lines = started["instructions"]?.stringValue?.split(separator: "\n").map(String.init) ?? []
            // The branch is told once the engine read the project's worktrees.
            let place = try #require(lines.first, "\(started)")
            #expect(place.hasPrefix("You are running inside Drakkar, in the main checkout (main) of project \(name)"))
            #expect(place.hasSuffix(" (folder \(folder))."), "\(place)")
            let rest = [
                WorkspaceToolInstructions.guideLine, WorkspaceToolInstructions.automationGuideLine,
                WorkspaceToolInstructions.workspacesLine,
            ]
            #expect(Array(lines.dropFirst()) == rest, "\(started)")

            let list = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
            let listed = try Self.mcpResult(try await postMCP(list, agent: "pane-main", to: host))
            let names = listed["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
            #expect(
                names == [
                    "create_workspaces", "list_workspaces", "workspace_status", "workspace_info", "merge_workspace",
                    "delete_workspace", "add_workspace_project", "message_workspace", "flows_list", "flow_get",
                    "flow_file_save", "flow_file_delete", "flow_save", "flow_group_save", "save_workspace_settings",
                    "workspace_settings",
                    "run_workspace_setup", "try_workspace_setup", "workspace_setup_guide", "backlog_list",
                    "backlog_get", "backlog_add", "backlog_update", "backlog_delete", "automation_save",
                    "automation_list", "automation_run", "automation_result", "automation_runs", "automation_guide",
                    "connection_list", "connection_call",
                ],
                "\(names)"
            )
            let stranger = try Self.mcpResult(try await postMCP(list, agent: "pane-stranger", to: host))
            #expect(stranger["tools"]?.arrayValue?.isEmpty == true, "\(stranger)")
        }
    }
}
