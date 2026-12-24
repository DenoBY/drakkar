#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation
import Synchronization

enum ConnectionProxyScenario {
    private static let name = "search"
    // Without a dot: macOS lets an app ask over plain http only what looks like the local network.
    private static let address = "http://search-server/mcp"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarServices/Connections/ConnectionSessionProxy.swift",
            "Sources/DrakkarServices/Connections/MCPURLSessionTransport.swift",
            "Sources/DrakkarServices/Connections/MCPClient.swift",
            "Sources/DrakkarModel/Agents/AgentProxy+Reach.swift",
            "Sources/DrakkarModel/Agents/NoProxy.swift",
            "Sources/DrakkarModel/MCP/ConnectionFailure.swift",
        ),
        summary:
            "This Mac's proxy set in Settings › Proxy leads Test connection to an MCP server nothing else reaches, "
            + "signed in to with its user and password; a 403 names Settings › Proxy in the card"
    ) { s in
        try await run(s)
    }

    private static func run(_ s: ScenarioContext) async throws {
        let proxy = FakeProxy()
        let http = try await s.prepare("Start a proxy that leads to \(name)'s server") {
            try await ScenarioHTTPServer.start { proxy.answer($0) }
        }
        defer { http.stop() }
        let repo = try await s.prepare("Make the repository shop") { try await s.disk.makeRepository("shop") }
        let projectWindow = try await s.openProject(repo)
        let connections = s.app.store.connections
        try await s.prepare("\(name), an MCP server at \(address)") {
            let server = MCPHTTPServer(url: address)
            try await connections.save(Connection(name: name, kind: .mcpHTTP(server)), replacing: nil)
        }

        let window = try await ProxySettingsScenario.openProxyPage(from: projectWindow, s: s)
        try await s.step("Click Custom") {
            try s.user.press(try s.ui.accessibleButton("Custom", in: window))
        } expect: {
            _ = try s.found(ProxySettingsScenario.field("Address", s, in: window), "the Address field")
        }
        try await s.step("Type the proxy's address with a user and password and press ↵") {
            let typed = "http://me:pass@127.0.0.1:\(http.port)\n"
            try ProxySettingsScenario.type(typed, into: "Address", s, in: window)
        } expect: {
            let store = try s.found(s.app.store.agentProxy, "the agents' proxy")
            try ScenarioCheckFailure.requireEqual(store.macProxy?.user, "me", "the proxy's user")
            try ScenarioCheckFailure.requireEqual(store.macProxy?.password, "pass", "its password")
        }

        try await s.step("Click Connections in the list") {
            try s.user.press(try s.ui.accessibleButton("Connections", in: window))
        } expect: {
            try s.ui.requireSettingsPage("Connections", in: window)
        }
        try await s.step("Click \(name)") {
            try s.user.press(try s.ui.accessibleButton(name, in: window))
        } expect: {
            _ = try s.ui.accessibleButton("Test connection", in: window)
        }
        try await s.step("Click Test connection", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Test connection", in: window))
        } expect: {
            guard case .passed? = connections.testing.states[name] else {
                throw ScenarioCheckFailure(
                    expected: "the test passing",
                    actual: "\(String(describing: connections.testing.states[name]))"
                )
            }
            try s.check(s.ui.showsText("find", in: window), "the server's tool", got: "none")
            let seen = proxy.seen
            try s.check(
                seen.allSatisfy { $0 == .init(target: address, isSignedIn: true) },
                "through it",
                got: "\(seen)"
            )
        }
        await s.shot("through-the-proxy", of: window)

        try await s.prepare("The server blocks the proxy's network") { proxy.block() }
        try await s.step("Click Test again", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Test again", in: window))
        } expect: {
            for words in [ConnectionFailure.forbidden.detail, ConnectionFailure.forbidden.fix] {
                try s.check(s.ui.showsText(words, in: window), words, got: "not shown")
            }
        }
        await s.shot("forbidden", of: window)
    }

    private nonisolated final class FakeProxy: Sendable {
        struct Seen: Sendable, Equatable {
            var target: String
            var isSignedIn: Bool
        }

        private struct State {
            var seen: [Seen] = []
            var isBlocked = false
        }

        private let state = Mutex(State())

        var seen: [Seen] { state.withLock { $0.seen } }

        func block() {
            state.withLock { $0.isBlocked = true }
        }

        func answer(_ request: ScenarioHTTPServer.Request) -> ScenarioHTTPServer.Response {
            let signIn = "Basic " + Data("me:pass".utf8).base64EncodedString()
            let isBlocked = state.withLock { state in
                let isSignedIn = request.headers["proxy-authorization"] == signIn
                state.seen.append(Seen(target: request.target, isSignedIn: isSignedIn))
                return state.isBlocked
            }
            guard !isBlocked else { return .init(status: 403, body: "Sorry, you have been blocked") }
            let json = try? JSONDecoder().decode(JSONValue.self, from: request.body)
            guard let id = json?["id"]?.intValue else { return .init(status: 202) }
            let result =
                json?["method"]?.stringValue == "initialize"
                ? #"{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"f","version":"1"}}"#
                : #"{"tools":[{"name":"find","description":"Finds","inputSchema":{"type":"object"}}]}"#
            return .json(#"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#)
        }
    }
}
#endif
