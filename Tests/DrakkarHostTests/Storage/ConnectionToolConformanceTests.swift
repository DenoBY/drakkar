import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// `connection_*` of the agents of a host that keeps a copy of the Mac's connections: the same answers on every host,
/// what is listed, the calls it refuses and the changes only the Mac makes.
extension HostSuites.HostConformanceTests {
    private static let project = "/srv/shop"

    /// Runs `body` with a host of `kind` that keeps connections, a client of it, the agent `main` placed in
    /// ``project`` and the Mac's connections synced to it.
    private func withSyncedHost(
        _ kind: HostKind,
        _ body: (_ client: HostClient) async throws -> Void
    ) async throws {
        switch kind {
        case .inProcess:
            let data = try LocalDisk().makeFolder(named: "drakkar-connection-tools")
            defer { try? FileManager.default.removeItem(at: data) }
            let folder = data.appending(path: ConnectionStore.folderName, directoryHint: .isDirectory)
            let store = ConnectionStore(folder: folder, log: DrakkarLog.silent)
            let host = InProcessHost(role: .server, connections: store)
            try await withSynced(host, body)
        case .linuxStdio:
            try await kind.withFreshHost { host, _ in try await withSynced(host, body) }
        }
    }

    private func withSynced(_ host: any HostUnderTest, _ body: (_ client: HostClient) async throws -> Void)
        async throws
    {
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        try await ConnectionsSync.bring(HostConnections(client: client), to: Self.source)
        let place = AgentWorkspace(project: Self.project, folder: Self.project)
        _ = try await client.call(.agentPlace, AgentPlacement(agentID: "main", workspace: place))
        try await body(client)
        await client.disconnect()
    }

    /// The Mac's connections: `OWN` and `ops.DB` bound to ``project``, `ZEBRA` to another, `FREE` to none; only
    /// `OWN` has its value.
    private static var source: ConnectionsSource {
        func secret(_ name: String, _ projects: [String]) -> SyncedConnection {
            SyncedConnection(
                name: name,
                definition: ["name": .string(name), "kind": "secret"],
                binding: ConnectionBinding(projects: projects)
            )
        }
        return ConnectionsSource(
            connections: [
                secret("FREE", []), secret("OWN", [project]), secret("ZEBRA", ["/srv/zebra"]),
                secret("ops.DB", [project + "/"]),
            ],
            secrets: [SecretKey(connection: "OWN", name: "OWN"): "sk_live_1"]
        )
    }

    private func tool(
        _ client: HostClient,
        _ tool: String,
        _ arguments: [String: JSONValue] = [:],
        inScratch: Bool = false
    ) async throws -> AgentToolAnswer {
        let facts = ConnectionToolFacts(users: [])
        return try await client.agentTool(
            AgentToolParams(
                agentID: inScratch ? "scratch" : "main",
                tool: tool,
                arguments: arguments,
                context: inScratch ? .scratch(.connection(facts, folder: "/tmp")) : .pane(.connection(facts))
            )
        )
    }

    @Test(arguments: HostKind.allCases)
    func connectionToolsAnswerAlikeOnEveryHost(kind: HostKind) async throws {
        try await withSyncedHost(kind) { client in
            let listed = try await tool(client, AutomationMCPTools.connectionList)
            #expect(!listed.isError, "\(listed.text)")
            let expected: JSONValue = [
                "connections": [
                    [
                        "connection": "OWN", "kind": "secret", "env": "OWN", "waits_for_allow": false,
                        "secrets": [["name": "OWN", "set": true]],
                    ],
                    [
                        "connection": "ops.DB", "kind": "secret", "env": "DB", "folder": "ops",
                        "waits_for_allow": false, "secrets": [["name": "DB", "set": false]],
                    ],
                ]
            ]
            #expect(listed.text == BacklogToolAnswers.text(of: expected), "\(listed.text)")
            #expect(!listed.text.contains("sk_live"))

            let scratch = try await tool(client, AutomationMCPTools.connectionList, inScratch: true)
            let json = (try? JSONDecoder().decode(JSONValue.self, from: Data(scratch.text.utf8))) ?? .null
            let names = json["connections"]?.arrayValue?.compactMap { $0["connection"]?.stringValue }
            #expect(names == ["FREE", "OWN", "ZEBRA", "ops.DB"], "\(scratch.text)")

            let foreign = try await tool(
                client,
                AutomationMCPTools.connectionCall,
                ["connection": "ZEBRA", "tool": "x"]
            )
            #expect(foreign.isError)
            #expect(foreign.text == "ZEBRA is not one of this project's connections: connection_list shows them.")
            let plain = try await tool(client, AutomationMCPTools.connectionCall, ["connection": "OWN", "tool": "x"])
            #expect(plain.isError)
            #expect(plain.text == "OWN is a plain secret, not a server: it is in your environment as $OWN.")

            let saved = try await tool(client, AutomationMCPTools.connectionSave, ["name": "NEW", "kind": "secret"])
            #expect(saved.isError && saved.text == ConnectionToolRules.onlyOnTheMac, "\(saved.text)")
            let deleted = try await tool(client, AutomationMCPTools.connectionDelete, ["name": "OWN"])
            #expect(deleted.isError && deleted.text == ConnectionToolRules.onlyOnTheMac, "\(deleted.text)")
        }
    }
}
