import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Hook routes of the Mac over its engine", .hangGuard)
struct HookRoutesConformanceTests {
    private struct EngineReceiver: HookReceiver {
        let engine: HostEngine
        var routes: Set<HookRoute> { engine.hookRoutes }
        var agents: Set<AgentKind> { engine.hookAgents }

        func queueHook(_ request: HookRequest) -> HookOrder.Pending<HookAnswer> { engine.queueHook(request) }
        func queueForget(session: String) { engine.queueForget(session: session) }
        func provideMCPTools(_ handler: any MCPToolHandler) { engine.provideMCPTools(handler) }
        func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) {
            engine.provideAgentEnvironment(provider)
        }
    }

    private func served(_ body: (LocalHookServer, HookEndpoint) async throws -> Void) async throws {
        let temp = try TempFolder()
        let engine = HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test"),
            platform: DarwinPlatform(
                processes: SystemProcessRunner(),
                trash: { _ in throw CocoaError(.featureUnsupported) }
            ),
            storage: .inMemory,
            adapters: HostAgentAdapters([ClaudeHostAdapter(folders: ClaudeFolders(root: temp.url))]),
            home: temp.url
        )
        EngineWindow.open(on: engine)
        let server = LocalHookServer(receiver: EngineReceiver(engine: engine))
        try await body(server, try await server.start())
        await server.stop()
    }

    private func response(to bytes: [UInt8], at endpoint: HookEndpoint) async throws -> String {
        let client = try RawClient(port: try #require(endpoint.url.port))
        try await client.open()
        try await client.send(String(bytes: bytes, encoding: .utf8) ?? "")
        return await client.readToEnd()
    }

    @Test(arguments: HookExchange.onEveryMachine)
    func answersAsEveryMachine(exchange: HookExchange) async throws {
        try await served { _, endpoint in
            let response = try await response(to: exchange.bytes(token: endpoint.token), at: endpoint)
            #expect(exchange.mismatch(in: response) == nil)
        }
    }

    @Test("The secrets of a pane go to no process outside it, through the engine's own look at the connection")
    func environment() async throws {
        try await served { server, endpoint in
            await server.provideAgentEnvironment(
                AgentEnvironmentProvider(paneSession: { _ in getpid() }, secrets: { _ in ["A_KEY": "a"] })
            )
            let head = "POST /env HTTP/1.1\r\nX-Drakkar-Token: \(endpoint.token)\r\nContent-Length: 0\r\n"
            let foreign = try await response(to: Array((head + "X-Drakkar-Agent: pane-a\r\n\r\n").utf8), at: endpoint)
            #expect(foreign.hasPrefix("HTTP/1.1 403 "))
            let nameless = try await response(to: Array((head + "\r\n").utf8), at: endpoint)
            #expect(nameless.hasPrefix("HTTP/1.1 400 "))
        }
    }
}
