import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(
    "A server's calls to an MCP server over real HTTP",
    .hangGuard,
    .enabled(if: LoopbackHTTPServer.curlAvailable, "curl is not installed")
)
struct ServerGatewayHTTPTests {
    private static let site = "/srv/site"

    private static func gateway(
        to url: String,
        headers: [String: String] = [:],
        values: [String: String] = [:],
        proxy: AgentProxy? = nil,
        folder: URL
    ) async throws -> MachineConnectionGateway {
        let store = ConnectionStore(folder: nil, log: .silent, proxy: { proxy })
        let connection = Connection(name: "web", kind: .mcpHTTP(MCPHTTPServer(url: url, headers: headers)))
        try await store.put(try connection.synced(binding: ConnectionBinding(projects: [site])))
        for (name, value) in values {
            try await store.putSecret(SecretKey(connection: "web", name: name), value: value, stamp: "1")
        }
        return MachineConnectionGateway.server(
            connections: ServerAutomationConnections(store: store, program: "/bin/false", log: .silent),
            processes: TestProcesses(),
            environment: [:],
            folder: folder,
            home: folder.path(percentEncoded: false)
        )
    }

    private static func call(
        _ gateway: MachineConnectionGateway,
        _ arguments: [String: JSONValue] = [:]
    ) async -> MCPToolResult {
        await gateway.call("web", tool: "search", arguments: arguments, for: .agent(.project(site)))
    }

    private static func message(of request: LoopbackHTTPServer.Request) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: request.body)
    }

    private static func mcpAnswer(
        _ request: LoopbackHTTPServer.Request,
        text: String = "found",
        headers: [String: String] = [:]
    ) -> LoopbackHTTPServer.Reply {
        let message = message(of: request)
        guard let id = message?["id"]?.intValue else { return .init(status: 202) }
        let result =
            message?["method"]?.stringValue == "initialize"
            ? #"{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"f","version":"1"}}"#
            : "{\"content\":[{\"type\":\"text\",\"text\":\"\(text)\"}]}"
        return .init(
            status: 200,
            headers: headers.merging(["Content-Type": "application/json"]) { own, _ in own },
            body: "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":\(result)}"
        )
    }

    @Test("The server gets the address, the key and the body as they are, then the session it gave")
    func requestOnTheWire() async throws {
        let temp = try TempFolder()
        let server = try LoopbackHTTPServer { Self.mcpAnswer($0, text: "найдено", headers: ["Mcp-Session-Id": "s-1"]) }
        let key = #"a"b\c d"#
        let gateway = try await Self.gateway(
            to: server.address + "?org=${ORG}",
            headers: ["X-Api-Key": "${API_KEY}"],
            values: ["API_KEY": key, "ORG": "acme"],
            folder: temp.url
        )
        let query = "ключ \"и\"\n" + String(repeating: "x", count: 200_000)
        #expect(await Self.call(gateway, ["query": .string(query)]) == MCPToolResult(text: "найдено"))
        await gateway.stopAll()

        let requests = server.requests
        #expect(
            requests.map { Self.message(of: $0)?["method"]?.stringValue }
                == ["initialize", "notifications/initialized", "tools/call"]
        )
        for request in requests {
            #expect(request.method == "POST")
            #expect(request.target == "/mcp?org=acme")
            #expect(request.headersByLowercaseName["x-api-key"] == key)
            #expect(request.headersByLowercaseName["content-type"] == "application/json")
            #expect(request.headersByLowercaseName["accept"] == "application/json, text/event-stream")
        }
        #expect(requests.map { $0.headersByLowercaseName["mcp-session-id"] } == [nil, "s-1", "s-1"])
        #expect(
            requests.map { $0.headersByLowercaseName["mcp-protocol-version"] } == [nil, "2025-06-18", "2025-06-18"]
        )
        let sent = try #require(requests.last.flatMap(Self.message))
        #expect(sent["params"]?["arguments"]?["query"]?.stringValue == query)
        let left = try FileManager.default.contentsOfDirectory(atPath: temp.url.path(percentEncoded: false))
        #expect(!left.contains { $0.hasPrefix("drakkar-mcp-") })
    }

    @Test("An event stream the server keeps open ends with its answer, and curl leaves")
    func openStream() async throws {
        let temp = try TempFolder()
        let server = try LoopbackHTTPServer { request in
            var reply = Self.mcpAnswer(request)
            guard reply.status == 200 else { return reply }
            reply.headers["Content-Type"] = "text/event-stream"
            reply.body = "data: \(reply.body)\n\n"
            reply.staysOpenUntilClientLeaves = true
            return reply
        }
        let gateway = try await Self.gateway(to: server.address, folder: temp.url)
        #expect(await Self.call(gateway) == MCPToolResult(text: "found"))
        #expect(await eventually { server.clientsGone == 2 })
        await gateway.stopAll()
    }

    @Test("A redirect is not followed: it would carry the key to another address")
    func redirect() async throws {
        let temp = try TempFolder()
        let other = try LoopbackHTTPServer { Self.mcpAnswer($0) }
        let server = try LoopbackHTTPServer { _ in .init(status: 307, headers: ["Location": other.address]) }
        let gateway = try await Self.gateway(
            to: server.address,
            headers: ["X-Api-Key": "${API_KEY}"],
            values: ["API_KEY": "k"],
            folder: temp.url
        )
        #expect(await Self.call(gateway) == .error("The server redirects somewhere else (307). Use the final address."))
        #expect(server.requests.count == 1)
        #expect(other.requests.isEmpty)
        await gateway.stopAll()
    }

    @Test("A port nobody listens on is a server that could not be reached")
    func refused() async throws {
        let temp = try TempFolder()
        let server = try LoopbackHTTPServer { Self.mcpAnswer($0) }
        let gateway = try await Self.gateway(to: server.address, folder: temp.url)
        #expect(await Self.call(gateway) == MCPToolResult(text: "found"))
        await gateway.stopAll()
        server.stop()

        let after = try await Self.gateway(to: server.address, folder: temp.url)
        var answer = MCPToolResult(text: "")
        #expect(
            await eventually {
                answer = await Self.call(after)
                return answer.isError
            }
        )
        #expect(answer.text.hasPrefix("Couldn't reach the server: "))
        await after.stopAll()
    }

    @Test("A proxy that refuses the tunnel is named, not the server")
    func proxyRefuses() async throws {
        let temp = try TempFolder()
        let fake = try LoopbackHTTPServer { _ in .init(status: 403) }
        let proxy = AgentProxy(address: String(fake.address.dropLast("/mcp".count)))
        let gateway = try await Self.gateway(to: "https://mcp.example.test/mcp", proxy: proxy, folder: temp.url)
        let answer = await Self.call(gateway)
        #expect(answer.isError)
        #expect(answer.text.hasPrefix("Couldn't reach the server through the proxy \(proxy.endpoint): "))
        #expect(answer.text.contains("403"), "\(answer.text)")
        await gateway.stopAll()
    }
}
