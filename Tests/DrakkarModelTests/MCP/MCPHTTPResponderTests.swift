import DrakkarModel
import Foundation
import Testing

@Suite("MCP HTTP responder")
struct MCPHTTPResponderTests {
    private struct FakeTools: MCPToolHandler {
        func tools(forAgent agentID: String) async -> [MCPTool] {
            [MCPTool(name: "for_\(agentID)", description: "A tool.", inputSchema: ["type": "object"])]
        }

        func instructions(forAgent agentID: String) async -> String? {
            "You are \(agentID)."
        }

        func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
            MCPToolResult(text: "\(tool) for \(agentID) with \(arguments.count)")
        }
    }

    private let early = MCPTool(name: "early", description: "Before.", inputSchema: ["type": "object"])
    private var responder: MCPHTTPResponder {
        MCPHTTPResponder(serverVersion: "1.2.3", toolsWithoutHandler: [early])
    }

    private func answer(
        _ body: String,
        agentID: String? = "pane-1",
        handler: (any MCPToolHandler)? = FakeTools()
    ) async -> MCPHTTPResponder.Answer {
        await responder.answer(to: Data(body.utf8), agentID: agentID, agent: .claude, handler: handler)
    }

    @Test("A notification is accepted, a ping replied, a body that is no request rejected")
    func protocolSteps() async {
        #expect(await answer(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == .accepted)
        guard case .reply(let pong) = MCPProtocol.step(for: Data(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#.utf8))
        else {
            Issue.record("ping is no reply")
            return
        }
        #expect(await answer(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#) == .ok(pong))
        guard case .rejected(let error) = MCPProtocol.step(for: Data("nope".utf8)) else {
            Issue.record("garbage is not rejected")
            return
        }
        #expect(await answer("nope") == .badRequest(error))
    }

    @Test("initialize gives the handler's instructions for the pane, none without a pane or a handler")
    func initialize() async {
        let body = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
        let expected = { (instructions: String?) in
            MCPHTTPResponder.Answer.ok(
                MCPProtocol.initializeResponse(
                    id: .number(1),
                    protocolVersion: "2025-06-18",
                    serverVersion: "1.2.3",
                    instructions: instructions
                )
            )
        }
        #expect(await answer(body) == expected("You are pane-1."))
        #expect(await answer(body, agentID: nil) == expected(nil))
        #expect(await answer(body, agentID: "") == expected(nil))
        #expect(await answer(body, handler: nil) == expected(nil))
    }

    @Test("tools/list gives the handler's tools for the pane, else the tools without a handler")
    func listTools() async {
        let body = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
        let handlers = await FakeTools().tools(forAgent: "pane-1")
        #expect(await answer(body) == .ok(MCPProtocol.toolsResponse(id: .number(2), tools: handlers)))
        let before = MCPHTTPResponder.Answer.ok(MCPProtocol.toolsResponse(id: .number(2), tools: [early]))
        #expect(await answer(body, agentID: nil) == before)
        #expect(await answer(body, handler: nil) == before)
    }

    @Test("tools/call goes to the handler; without a pane it names the agent, without a handler it says to wait")
    func callTool() async {
        let body =
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"workspace_info","arguments":{"a":1}}}"#
        let expected = { (result: MCPToolResult) in
            MCPHTTPResponder.Answer.ok(MCPProtocol.callResponse(id: .number(3), result: result))
        }
        #expect(await answer(body) == expected(MCPToolResult(text: "workspace_info for pane-1 with 1")))
        #expect(await answer(body, agentID: nil) == expected(.error(MCPProtocol.noAgent(.claude))))
        #expect(await answer(body, agentID: "", handler: nil) == expected(.error(MCPProtocol.noAgent(.claude))))
        #expect(await answer(body, handler: nil) == expected(.error(MCPHTTPResponder.notReady)))
    }
}
