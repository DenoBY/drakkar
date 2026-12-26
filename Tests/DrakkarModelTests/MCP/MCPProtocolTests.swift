import DrakkarModel
import Foundation
import Testing

@Suite("MCP protocol")
struct MCPProtocolTests {
    private func step(_ body: String) -> MCPProtocol.Step {
        MCPProtocol.step(for: Data(body.utf8))
    }

    private func json(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// The JSON of a step answered without the handler.
    private func reply(_ body: String) throws -> JSONValue {
        guard case .reply(let data) = step(body) else {
            Issue.record("expected a reply to \(body)")
            return .null
        }
        return try json(data)
    }

    @Test("server/discover, which Claude Code sends first, is an unknown method")
    func discover() throws {
        let response = try reply(#"{"jsonrpc":"2.0","id":0,"method":"server/discover","params":{}}"#)
        #expect(response["id"] == 0)
        #expect(response["error"]?["code"] == -32601)
        #expect(response["result"] == nil)
    }

    @Test("initialize echoes a protocol version the server knows and falls back to the newest")
    func initializeVersion() {
        let known = step(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        #expect(known == .initialize(id: .number(1), protocolVersion: "2025-03-26"))
        let future = step(
            #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"2026-07-28"}}"#
        )
        #expect(future == .initialize(id: .string("a"), protocolVersion: "2025-11-25"))
        let none = step(#"{"jsonrpc":"2.0","id":2,"method":"initialize"}"#)
        #expect(none == .initialize(id: .number(2), protocolVersion: "2025-11-25"))
    }

    @Test("The initialize result carries the tools capability, the server info and the instructions")
    func initializeResult() throws {
        let data = MCPProtocol.initializeResponse(
            id: .number(1),
            protocolVersion: "2025-11-25",
            serverVersion: "1.0",
            instructions: "You are in workspace login-form."
        )
        #expect(
            try json(data) == [
                "jsonrpc": "2.0", "id": 1,
                "result": [
                    "protocolVersion": "2025-11-25",
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "drakkar", "version": "1.0"],
                    "instructions": "You are in workspace login-form.",
                ],
            ]
        )
        let bare = MCPProtocol.initializeResponse(
            id: .number(1),
            protocolVersion: "x",
            serverVersion: "1",
            instructions: ""
        )
        #expect(try json(bare)["result"]?["instructions"] == nil)
    }

    @Test("Notifications and responses are accepted without a reply")
    func notifications() {
        #expect(step(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == .accepted)
        #expect(step(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#) == .accepted)
        #expect(step(#"{"jsonrpc":"2.0","id":5,"result":{}}"#) == .accepted)
    }

    @Test("ping answers an empty object")
    func ping() throws {
        #expect(try reply(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#) == ["jsonrpc": "2.0", "id": 7, "result": [:]])
    }

    @Test("tools/list lists every tool with a name, description and object schema")
    func toolsList() throws {
        #expect(step(#"{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{}}"#) == .listTools(id: .number(3)))
        let data = MCPProtocol.toolsResponse(
            id: .number(3),
            tools: DrakkarMCPTools.definitions(branchTypes: ["feature"], agents: TestAgents.registry)
        )
        let tools = try #require(try json(data)["result"]?["tools"]?.arrayValue)
        #expect(
            tools.compactMap { $0["name"]?.stringValue }
                == [
                    "create_workspaces", "list_workspaces", "workspace_status", "workspace_info", "merge_workspace",
                    "delete_workspace", "add_workspace_project", "message_workspace",
                ]
        )
        #expect(Set(tools.compactMap { $0["name"]?.stringValue }) == DrakkarMCPTools.names)
        for tool in tools {
            #expect(tool["description"]?.stringValue?.isEmpty == false)
            #expect(tool["inputSchema"]?["type"] == "object")
        }
    }

    @Test("create_workspaces takes the branch types from Settings, and projects on each task")
    func createSchema() throws {
        let tool = try #require(
            DrakkarMCPTools.definitions(branchTypes: ["feature", "hotfix"], agents: TestAgents.registry).first {
                $0.name == "create_workspaces"
            }
        )
        let items = try #require(tool.inputSchema.value(atPath: "properties.tasks.items"))
        #expect(items.value(atPath: "properties.type.enum") == ["feature", "hotfix"])
        #expect(items.value(atPath: "properties.projects.type") == "array")
        #expect(items.value(atPath: "properties.projects.items.type") == "string")
        #expect(items.value(atPath: "properties.projects.minItems") == 1)
        // Required only in a folder of several repositories, which the arguments check.
        #expect(items["required"] == ["task", "name", "type"])
        #expect(tool.inputSchema.value(atPath: "properties.tasks.minItems") == 1)

        let free = try #require(
            DrakkarMCPTools.definitions(branchTypes: [], agents: TestAgents.registry).first {
                $0.name == "create_workspaces"
            }
        )
        #expect(free.inputSchema.value(atPath: "properties.tasks.items.properties.type.enum") == nil)
    }

    #if DEBUG
        @Test("create_workspaces asks which agent only when there is a choice")
        func createSchemaAgents() {
            func agents(_ offered: [AgentKind]) -> JSONValue? {
                DrakkarMCPTools.definitions(branchTypes: [], agents: TestAgents.registry, offered: offered)
                    .first { $0.name == "create_workspaces" }?
                    .inputSchema.value(atPath: "properties.tasks.items.properties.agent.enum")
            }
            #expect(agents([.claude]) == nil)
            #expect(agents([.claude, .fake]) == ["claude", "fake"])
        }
    #endif

    @Test("merge_workspace says it is only for a merge the user asks for, and takes a workspace, delete and title")
    func mergeSchema() throws {
        let tool = try #require(
            DrakkarMCPTools.definitions(branchTypes: [], agents: TestAgents.registry).first {
                $0.name == DrakkarMCPTools.mergeWorkspace
            }
        )
        #expect(tool.description.contains("Use ONLY when the user asks you to merge; never on your own initiative."))
        #expect(tool.inputSchema.value(atPath: "properties.workspace.type") == "string")
        #expect(tool.inputSchema.value(atPath: "properties.delete.type") == "boolean")
        #expect(tool.inputSchema.value(atPath: "properties.title.type") == "string")
        #expect(tool.inputSchema["required"] == nil)
    }

    @Test("delete_workspace says it is only for a delete the user asks for, and takes only a workspace")
    func deleteSchema() throws {
        let tool = try #require(
            DrakkarMCPTools.definitions(branchTypes: [], agents: TestAgents.registry).first {
                $0.name == DrakkarMCPTools.deleteWorkspace
            }
        )
        #expect(
            tool.description.contains("Use ONLY when the user asks you to delete it; never on your own initiative.")
        )
        #expect(tool.inputSchema.value(atPath: "properties.workspace.type") == "string")
        #expect(tool.inputSchema.value(atPath: "properties.delete") == nil)
        #expect(tool.inputSchema["required"] == nil)
        let call = step(
            #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"delete_workspace","arguments":{}}}"#
        )
        #expect(call == .callTool(id: .number(7), name: "delete_workspace", arguments: [:]))
    }

    @Test("add_workspace_project takes a required project and an optional workspace, and is a known tool")
    func addProjectSchema() throws {
        let tool = try #require(
            DrakkarMCPTools.definitions(branchTypes: [], agents: TestAgents.registry).first {
                $0.name == DrakkarMCPTools.addWorkspaceProject
            }
        )
        #expect(tool.description.contains("several repositories"))
        #expect(tool.inputSchema.value(atPath: "properties.project.type") == "string")
        #expect(tool.inputSchema.value(atPath: "properties.workspace.type") == "string")
        #expect(tool.inputSchema["required"] == ["project"])
        #expect(tool.inputSchema["additionalProperties"] == false)
        let call = step(
            #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"add_workspace_project","arguments":{"project":"api"}}}"#
        )
        #expect(call == .callTool(id: .number(9), name: "add_workspace_project", arguments: ["project": "api"]))
    }

    @Test("tools/call of a known tool hands over its arguments; missing arguments are an empty object")
    func toolCall() {
        let call = step(
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"workspace_status","arguments":{"workspace":"login-form"}}}"#
        )
        #expect(call == .callTool(id: .number(4), name: "workspace_status", arguments: ["workspace": "login-form"]))
        let bare = step(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"workspace_info"}}"#)
        #expect(bare == .callTool(id: .number(5), name: "workspace_info", arguments: [:]))
    }

    @Test("tools/call of a backlog tool reaches the handler")
    func backlogToolCall() {
        for name in BacklogMCPTools.names {
            let call = step(
                #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(name)","arguments":{"number":12}}}"#
            )
            #expect(call == .callTool(id: .number(7), name: name, arguments: ["number": 12]))
        }
    }

    @Test("tools/call of an unknown tool, without a name or with non-object arguments is invalid params")
    func badToolCall() throws {
        for body in [
            #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"push_workspace"}}"#,
            #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{}}"#,
            #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"workspace_info","arguments":[1]}}"#,
        ] {
            let response = try reply(body)
            #expect(response["id"] == 6)
            #expect(response["error"]?["code"] == -32602)
        }
    }

    @Test("A tool result is one text block, with isError only when the call failed")
    func callResult() throws {
        let ok = MCPProtocol.callResponse(id: .number(8), result: MCPToolResult(text: "done"))
        #expect(try json(ok)["result"] == ["content": [["type": "text", "text": "done"]]])
        let failed = MCPProtocol.callResponse(id: .number(8), result: .error("no"))
        #expect(try json(failed)["result"] == ["content": [["type": "text", "text": "no"]], "isError": true])
    }

    @Test("Malformed JSON is a parse error and a batch an invalid request, both with a null id")
    func malformed() throws {
        for (body, code) in [
            ("{not json", -32700), (#"[{"jsonrpc":"2.0","id":1,"method":"ping"}]"#, -32600), ("{}", -32600),
        ] {
            guard case .rejected(let data) = step(body) else {
                Issue.record("expected a rejection of \(body)")
                continue
            }
            let response = try json(data)
            #expect(response["id"] == .null)
            #expect(response["error"]?["code"] == .number(Double(code)))
        }
    }
}
