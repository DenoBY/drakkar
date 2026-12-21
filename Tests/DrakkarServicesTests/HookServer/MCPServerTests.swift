import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

private let testSession = "1b6e0003-4c2d-4e8f-9a1b-2c3d4e5f6a7b"

@Suite("MCP server on the hook listener", .hangGuard)
struct MCPServerTests {
    private struct FakeTools: MCPToolHandler {
        func tools(forAgent agentID: String) async -> [MCPTool] {
            guard agentID == "pane-1" else { return [] }
            return DrakkarMCPTools.definitions(
                branchTypes: ["feature", "bugfix"],
                agents: AgentDefinitions.known.registry
            )
        }

        func instructions(forAgent agentID: String) async -> String? {
            "You are \(agentID)."
        }

        func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
            MCPToolResult(text: "\(tool) for \(agentID)")
        }
    }

    private func post(
        _ body: String,
        to url: URL,
        token: String? = "t0k",
        agent: String? = "pane-1",
        method: String = "POST"
    ) async throws -> (status: Int, json: JSONValue?) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = method == "POST" ? Data(body.utf8) : nil
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-Drakkar-Token")
        request.setValue(agent, forHTTPHeaderField: "X-Drakkar-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        // Not `nil`: JSONValue takes a nil literal as JSON null.
        let json: JSONValue? = data.isEmpty ? .none : try JSONDecoder().decode(JSONValue.self, from: data)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, json)
    }

    private func started(
        receiver: RecordingHookReceiver = RecordingHookReceiver()
    ) async throws -> (LocalHookServer, HookEndpoint) {
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        await server.provideMCPTools(FakeTools())
        return (server, try await server.start())
    }

    @Test("initialize answers with the agent's instructions; tools/list with the handler's tools")
    func initializeAndList() async throws {
        let (server, endpoint) = try await started()
        #expect(endpoint.mcpURL.absoluteString == "http://127.0.0.1:\(endpoint.url.port ?? 0)/mcp")
        let initialize = try await post(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
            to: endpoint.mcpURL
        )
        #expect(initialize.status == 200)
        let result = try #require(initialize.json?["result"])
        #expect(result["protocolVersion"] == "2025-06-18")
        #expect(result["serverInfo"] == ["name": "drakkar", "version": "1.2.3"])
        #expect(result["instructions"] == "You are pane-1.")

        let list = try await post(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#, to: endpoint.mcpURL)
        let tools = try #require(list.json?["result"]?["tools"]?.arrayValue)
        #expect(tools.compactMap { $0["name"]?.stringValue }.count == DrakkarMCPTools.names.count)

        let other = try await post(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#,
            to: endpoint.mcpURL,
            agent: "pane-2"
        )
        #expect(other.json?["result"]?["tools"]?.arrayValue?.isEmpty == true)
        await server.stop()
    }

    @Test("An agent that connects before the tools are there gets its instructions and list once they are")
    func earlyAgentWaits() async throws {
        let server = LocalHookServer(receiver: RecordingHookReceiver(), token: "t0k")
        let endpoint = try await server.start()
        let initialize = Task {
            try await post(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#, to: endpoint.mcpURL)
        }
        let list = Task { try await post(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#, to: endpoint.mcpURL) }
        #expect(await eventually { server.openToolCalls == 2 })
        let call = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"workspace_info"}}"#
        #expect(try await post(call, to: endpoint.mcpURL).json?["result"]?["isError"] == true)

        await server.provideMCPTools(FakeTools())
        #expect(try await initialize.value.json?["result"]?["instructions"] == "You are pane-1.")
        #expect(try await list.value.json?["result"]?["tools"]?.arrayValue?.count == DrakkarMCPTools.names.count)
        await server.stop()
    }

    @Test("A tool call past the time it has is closed without an answer; one of a connection has its own time")
    func toolCallDeadline() async throws {
        let server = LocalHookServer(
            receiver: RecordingHookReceiver(),
            token: "t0k",
            limits: HookLimits(toolCall: .milliseconds(300), connectionCall: .seconds(3600))
        )
        let gated = GatedCalls()
        await server.provideMCPTools(gated)
        let endpoint = try await server.start()
        func call(_ tool: String) -> String {
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"\#(tool)","arguments":{}}}"#
        }
        let connection = Task { try await post(call("connection_call"), to: endpoint.mcpURL) }
        #expect(await eventually { gated.started.withLock { $0 } == 1 })
        await #expect(throws: URLError.self) { try await post(call("list_workspaces"), to: endpoint.mcpURL) }
        #expect(server.openToolCalls == 1)
        gated.release()
        #expect(try await connection.value.status == 200)
        await server.stop()
    }

    @Test("A notification gets 202 without a body")
    func notification() async throws {
        let (server, endpoint) = try await started()
        let reply = try await post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, to: endpoint.mcpURL)
        #expect(reply.status == 202)
        #expect(reply.json == nil)
        await server.stop()
    }

    @Test("A tool call goes to the handler with the pane id; without one it is an error result")
    func toolCall() async throws {
        let (server, endpoint) = try await started()
        let call = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"workspace_info"}}"#
        let known = try await post(call, to: endpoint.mcpURL)
        #expect(known.json?["result"] == ["content": [["type": "text", "text": "workspace_info for pane-1"]]])

        let anonymous = try await post(call, to: endpoint.mcpURL, agent: nil)
        #expect(anonymous.status == 200)
        #expect(anonymous.json?["result"]?["isError"] == true)
        await server.stop()
    }

    /// Tools whose calls run until they are cancelled.
    private final class HeldCalls: MCPToolHandler {
        let started = Mutex(false)
        let cancelled = Mutex(false)

        func tools(forAgent agentID: String) async -> [MCPTool] { [] }

        func instructions(forAgent agentID: String) async -> String? { nil }

        func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
            started.withLock { $0 = true }
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            cancelled.withLock { $0 = true }
            return MCPToolResult(text: "too late")
        }
    }

    @Test("A call of a connection the agent drops stops: its command does not hold a slot for half an hour")
    func droppedConnectionCall() async throws {
        let server = LocalHookServer(receiver: RecordingHookReceiver(), token: "t0k")
        let held = HeldCalls()
        await server.provideMCPTools(held)
        let endpoint = try await server.start()
        let body =
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"connection_call","#
            + #""arguments":{"connection":"box","tool":"exec","arguments":{"command":"sleep 900"}}}}"#
        let call = Task { try await post(body, to: endpoint.mcpURL) }
        #expect(await eventually { held.started.withLock { $0 } })
        call.cancel()
        #expect(await eventually { held.cancelled.withLock { $0 } })
        await server.stop()
    }

    /// Tools whose calls wait until the test lets them go.
    private final class GatedCalls: MCPToolHandler {
        let started = Mutex(0)
        private let (gate, open) = AsyncStream.makeStream(of: Void.self)

        func tools(forAgent agentID: String) async -> [MCPTool] { [] }

        func instructions(forAgent agentID: String) async -> String? { nil }

        func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
            started.withLock { $0 += 1 }
            for await _ in gate {}
            return MCPToolResult(text: "done")
        }

        func release() {
            open.finish()
        }
    }

    @Test("Tool calls hold slots of their own: one too many gets 503, and status hooks keep theirs")
    func toolCallsHaveAPoolOfTheirOwn() async throws {
        let server = LocalHookServer(
            receiver: RecordingHookReceiver(),
            token: "t0k",
            limits: HookLimits(generalConnections: 2, toolCalls: 1)
        )
        let gated = GatedCalls()
        await server.provideMCPTools(gated)
        let endpoint = try await server.start()
        let call = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_workspaces","arguments":{}}}"#
        let held = Task { try await post(call, to: endpoint.mcpURL) }
        #expect(await eventually { gated.started.withLock { $0 } == 1 })
        #expect(server.openToolCalls == 1)
        #expect(await eventually { server.openConnections == 0 })

        #expect(try await post(call, to: endpoint.mcpURL).status == 503)
        let hook = #"{"hook_event_name":"Stop","session_id":"\#(testSession)","cwd":"/tmp/x"}"#
        for _ in 0..<3 {
            #expect(try await post(hook, to: endpoint.url).status == 200)
        }

        gated.release()
        #expect(try await held.value.status == 200)
        #expect(await eventually { server.openToolCalls == 0 })
        await server.stop()
    }

    @Test("Without the token /mcp is refused; GET gets 405, other paths 404, /hook still takes events")
    func routing() async throws {
        let receiver = RecordingHookReceiver()
        let (server, endpoint) = try await started(receiver: receiver)
        let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
        #expect(try await post(ping, to: endpoint.mcpURL, token: nil).status == 403)
        #expect(try await post(ping, to: endpoint.mcpURL, token: "wrong").status == 403)
        #expect(try await post(ping, to: endpoint.mcpURL).json?["result"] == [:])
        #expect(try await post("", to: endpoint.mcpURL, method: "GET").status == 405)
        let other = endpoint.url.deletingLastPathComponent().appending(path: "other")
        #expect(try await post(ping, to: other).status == 404)

        let hook = #"{"hook_event_name":"Stop","session_id":"\#(testSession)","cwd":"/tmp/x"}"#
        #expect(try await post(hook, to: endpoint.url).status == 200)
        var events = receiver.events.makeAsyncIterator()
        #expect(await events.next()?.endsTurn == true)
        await server.stop()
    }

    @Test("A request to /mcp without the token is refused right after the headers")
    func refusedBeforeBody() async throws {
        let (server, endpoint) = try await started()
        let client = try RawClient(port: try #require(endpoint.url.port))
        try await client.open()
        try await client.send("POST /mcp HTTP/1.1\r\nContent-Length: 1000000\r\n\r\n{")
        #expect(await client.readToEnd().hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
        await server.stop()
    }
}
