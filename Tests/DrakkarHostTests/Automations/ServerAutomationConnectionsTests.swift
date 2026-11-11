import DrakkarModel
import Testing

@testable import DrakkarHost

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

@Suite("The connections a server's runs reach")
struct ServerAutomationConnectionsTests {
    private static let program = "/home/dev/.drakkar-host/bin/drakkar-host"

    /// A server's copy of the Mac's connections: a stdio server and an HTTP one with secrets, an SSH connection, a
    /// plain secret in a folder, and a folder bound to another project.
    private static func connections() async throws -> (ServerAutomationConnections, ConnectionStore) {
        let store = ConnectionStore(folder: nil, log: SilentLog())
        let kept: [SyncedConnection] = [
            SyncedConnection(
                name: "logs",
                definition: [
                    "name": "logs", "kind": "mcp",
                    "server": ["command": "logs-mcp", "args": ["--token", "${TOKEN}"], "env": ["KEY": "${TOKEN}"]],
                ]
            ),
            SyncedConnection(
                name: "docs",
                definition: [
                    "name": "docs", "kind": "mcp",
                    "server": ["url": "https://docs.example/mcp", "headers": ["Authorization": "Bearer ${TOKEN}"]],
                ]
            ),
            SyncedConnection(name: "prod", definition: ["name": "prod", "kind": "ssh", "host": "prod", "user": "u"]),
            SyncedConnection(name: "billing.API_KEY", definition: ["name": "billing.API_KEY", "kind": "secret"]),
            SyncedConnection(
                name: "other.db",
                definition: ["name": "other.db", "kind": "mcp", "server": ["command": "db-mcp"]],
                project: "/srv/other"
            ),
        ]
        for connection in kept { try await store.put(connection) }
        try await store.putSecret(SecretKey(connection: "logs", name: "TOKEN"), value: "s3cret", stamp: "1")
        try await store.putSecret(SecretKey(connection: "docs", name: "TOKEN"), value: "d0cs", stamp: "1")
        try await store.putSecret(SecretKey(connection: "billing.API_KEY", name: "API_KEY"), value: "k3y", stamp: "1")
        return (ServerAutomationConnections(store: store, program: program, log: SilentLog()), store)
    }

    private static func automation(tools: [String] = [], secretFrom: String? = nil) -> Automation {
        var automation = Automation(id: UUID(), name: "Logs", schedule: .everyHour)
        automation.projectPath = "/srv/site"
        automation.tools = tools
        automation.secretFrom = secretFrom
        return automation
    }

    @Test("A run's servers: its own as mcp-run, a stdio one as mcp-launch, an HTTP one with its values filled in")
    func servers() async throws {
        let (source, _) = try await Self.connections()
        let run = UUID()
        let servers = try await source.servers(of: Self.automation(tools: ["logs.search", "docs.read"]), run: run)
        #expect(servers.map(\.name) == [AutomationInboxTools.serverName, "logs", "docs"])
        guard case .stdio(let own) = servers[0].transport, case .stdio(let logs) = servers[1].transport,
            case .http(let docs) = servers[2].transport
        else {
            Issue.record("\(servers)")
            return
        }
        #expect(own.command == Self.program && own.args == ["mcp-run", "--run", run.uuidString.lowercased()])
        #expect(logs.command == Self.program && logs.args == ["mcp-launch", "logs"] && logs.env.isEmpty)
        #expect(docs.headers == ["Authorization": "Bearer d0cs"])
        #expect(await source.turnedOff(for: Self.automation(tools: ["logs.search"])) == ["docs", "other.db", "prod"])
    }

    @Test("A connection gone, bound to another project or reached over SSH stops the run, before anything starts")
    func refused() async throws {
        let (source, _) = try await Self.connections()
        let gone = Self.automation(tools: ["nowhere.search"])
        #expect(await source.stands(gone))
        let bound = Self.automation(tools: ["other.db.query"])
        #expect(await source.stands(bound))
        await #expect(throws: AutomationConnectionRefusal("other.db is bound to another project")) {
            try await source.checkReach(of: bound)
        }
        let ssh = Self.automation(tools: ["prod.exec"])
        #expect(await source.stands(ssh))
        await #expect(
            throws: AutomationConnectionRefusal("prod is an SSH connection, which Drakkar reaches only from the Mac.")
        ) {
            try await source.checkReach(of: ssh)
        }
        #expect(await !source.stands(Self.automation(tools: ["logs.search"])))
    }

    @Test("A script gets a plain secret under its folder's env name; a stdio server is launched with its values")
    func secrets() async throws {
        let (source, store) = try await Self.connections()
        let secrets = try await source.scriptSecrets(of: Self.automation(secretFrom: "billing.API_KEY"))
        #expect(secrets?.variables == ["BILLING_API_KEY": "k3y"] && secrets?.hidden == ["k3y"])
        let launched = try await source.launch(
            "logs",
            environment: ["PATH": "/usr/bin", "GITHUB_TOKEN": "x", "DRAKKAR_AGENT_ID": "pane"]
        )
        #expect(launched.command == "logs-mcp" && launched.args == ["--token", "s3cret"])
        #expect(launched.env == ["PATH": "/usr/bin", "KEY": "s3cret"])
        try await store.deleteSecrets([SecretKey(connection: "logs", name: "TOKEN")])
        await #expect(
            throws: AutomationConnectionRefusal("logs: TOKEN has no value yet. Set it in Settings > Connections.")
        ) {
            _ = try await source.launch("logs", environment: [:])
        }
    }
}
