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
            SyncedConnection(
                name: "prod",
                definition: ["name": "prod", "kind": "ssh", "host": "prod", "user": "u"],
                machine: "dev-2"
            ),
            SyncedConnection(
                name: "logs-box",
                definition: [
                    "name": "logs-box", "kind": "ssh", "host": "logs.example.com", "port": 2222, "user": "deploy",
                ],
                keyPath: "~/.ssh/logs_ed25519",
                machine: "dev-1",
                knownHosts: ["[logs.example.com]:2222 ssh-ed25519 AAAAC3Nza"]
            ),
            SyncedConnection(name: "billing.API_KEY", definition: ["name": "billing.API_KEY", "kind": "secret"]),
            SyncedConnection(
                name: "other.db",
                definition: ["name": "other.db", "kind": "mcp", "server": ["command": "db-mcp"]],
                binding: ConnectionBinding(projects: ["/srv/other"])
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
        #expect(
            await source.turnedOff(for: Self.automation(tools: ["logs.search"])) == [
                "docs", "logs-box", "other.db", "prod",
            ]
        )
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
        await #expect(throws: AutomationConnectionRefusal("prod is an SSH connection with no key on dev-2.")) {
            try await source.checkReach(of: ssh)
        }
        #expect(await !source.stands(Self.automation(tools: ["logs.search"])))
    }

    @Test("An SSH connection with a key on this server is its mcp-ssh, and its scripts' ssh; the key stays here")
    func sshWithAKeyHere() async throws {
        let (source, _) = try await Self.connections()
        let automation = Self.automation(tools: ["logs-box.exec", "prod.exec"])
        #expect(await source.sshNames(of: automation) == ["logs-box"])
        let servers = try await source.servers(of: Self.automation(tools: ["logs-box.exec"]), run: UUID())
        guard case .stdio(let ssh)? = servers.last?.transport else {
            Issue.record("\(servers)")
            return
        }
        #expect(ssh.command == Self.program && ssh.args == ["mcp-ssh", "logs-box"] && ssh.env.isEmpty)
        let secrets = try await source.scriptSecrets(of: Self.automation(secretFrom: "logs-box"))
        #expect(secrets?.sshName == "logs-box" && secrets?.variables.isEmpty == true)

        let target = SSHTarget(
            host: "logs.example.com",
            port: 2222,
            user: "deploy",
            keyPath: "~/.ssh/logs_ed25519",
            machine: "dev-1",
            knownHosts: []
        )
        let request = target.request(
            key: SSHKeyPath.expanded("~/.ssh/logs_ed25519", home: "/home/dev"),
            knownHosts: "/tmp/k",
            command: "tail -n 5 app.log",
            timeout: .seconds(5)
        )
        #expect(request.arguments.contains("/home/dev/.ssh/logs_ed25519"))
        #expect(request.arguments.contains("BatchMode=yes") && request.arguments.contains("StrictHostKeyChecking=yes"))
        #expect(Array(request.arguments.suffix(3)) == ["--", "logs.example.com", "tail -n 5 app.log"])
        #expect(!request.inheritsEnvironment)
    }

    @Test("The path of a key here is looked at, never read: there, a file, readable by its owner alone")
    func keyCheck() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "keycheck-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = folder.appending(path: "id_ed25519")
        try Data("not a key".utf8).write(to: key)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: key.path(percentEncoded: false))
        let home = folder.path(percentEncoded: false)
        #expect(ConnectionService.checkKey(at: "~/id_ed25519", home: home) == .readableByOthers)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: key.path(percentEncoded: false))
        #expect(ConnectionService.checkKey(at: "~/id_ed25519", home: home) == .ok)
        #expect(ConnectionService.checkKey(at: "~/missing", home: home) == .missing)
        #expect(ConnectionService.checkKey(at: home, home: home) == .notAFile)
    }

    @Test("A script gets a plain secret under its own name; a stdio server is launched with its values")
    func secrets() async throws {
        let (source, store) = try await Self.connections()
        let secrets = try await source.scriptSecrets(of: Self.automation(secretFrom: "billing.API_KEY"))
        #expect(secrets?.variables == ["API_KEY": "k3y"] && secrets?.hidden == ["k3y"])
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
