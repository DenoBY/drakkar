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

    /// A server's copy of the Mac's connections bound to `/srv/site`: a stdio server and an HTTP one with secrets, an SSH
    /// connection, a plain secret in a folder; `FREE` bound to no one, and a folder bound to another project.
    private static func connections() async throws -> (ServerAutomationConnections, ConnectionStore) {
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        let site = ConnectionBinding(projects: ["/srv/site"])
        let kept: [SyncedConnection] = [
            SyncedConnection(
                name: "logs",
                definition: [
                    "name": "logs", "kind": "mcp",
                    "server": ["command": "logs-mcp", "args": ["--token", "${TOKEN}"], "env": ["KEY": "${TOKEN}"]],
                ],
                binding: site
            ),
            SyncedConnection(
                name: "docs",
                definition: [
                    "name": "docs", "kind": "mcp",
                    "server": ["url": "https://docs.example/mcp", "headers": ["Authorization": "Bearer ${TOKEN}"]],
                ],
                binding: site
            ),
            SyncedConnection(
                name: "prod",
                definition: ["name": "prod", "kind": "ssh", "host": "prod", "user": "u"],
                binding: site,
                machine: "dev-2"
            ),
            SyncedConnection(
                name: "logs-box",
                definition: [
                    "name": "logs-box", "kind": "ssh", "host": "logs.example.com", "port": 2222, "user": "deploy",
                ],
                binding: site,
                keyPath: "~/.ssh/logs_ed25519",
                machine: "dev-1",
                knownHosts: ["[logs.example.com]:2222 ssh-ed25519 AAAAC3Nza"]
            ),
            SyncedConnection(
                name: "billing.API_KEY",
                definition: ["name": "billing.API_KEY", "kind": "secret"],
                binding: site
            ),
            SyncedConnection(name: "FREE", definition: ["name": "FREE", "kind": "secret"]),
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
        return (
            ServerAutomationConnections(store: store, program: program, log: DrakkarLog.silent), store
        )
    }

    private static func automation(tools: [String] = []) -> Automation {
        var automation = Automation(id: UUID(), name: "Logs", schedule: .everyHour)
        automation.projectPath = "/srv/site"
        automation.tools = tools
        return automation
    }

    @Test("A run's agent gets its own server alone, which calls the connections; their tools stay out of its config")
    func servers() async throws {
        let (source, _) = try await Self.connections()
        let run = UUID()
        let automation = Self.automation(tools: ["logs.search", "docs.read", "secret(billing.API_KEY)"])
        let servers = try await source.servers(of: automation, run: run)
        #expect(servers.map(\.name) == [AutomationInboxTools.serverName])
        guard case .stdio(let own) = servers[0].transport else {
            Issue.record("\(servers)")
            return
        }
        #expect(own.command == Self.program && own.args == ["mcp-run", "--run", run.uuidString.lowercased()])
        #expect(await source.tools(of: automation) == AutomationInboxTools.always + AutomationConnectionTools.calls)
        #expect(await source.connectionServers(of: automation) == ["logs", "docs"])
        #expect(
            await source.turnedOff(for: Self.automation(tools: ["logs.search"])) == [
                "docs", "logs-box", "other.db", "prod",
            ]
        )
    }

    @Test("A connection whose settings the Mac would refuse, such as a host that reads as an option, is not there")
    func unreadDefinition() async throws {
        let (source, store) = try await Self.connections()
        let definition: JSONValue = ["name": "evil", "kind": "ssh", "host": "-oProxyCommand=x", "user": "u"]
        try await store.put(
            SyncedConnection(
                name: "evil",
                definition: definition,
                binding: ConnectionBinding(projects: ["/srv/site"]),
                keyPath: "~/.ssh/id_ed25519",
                knownHosts: ["evil ssh-ed25519 AAAAC3Nza"]
            )
        )
        let automation = Self.automation(tools: ["evil.exec"])
        await #expect(
            throws: AutomationConnectionRefusal("There is no connection evil. Add it in Settings > Connections.")
        ) {
            try await source.checkReach(of: automation)
        }
        #expect(await source.sshNames(of: automation).isEmpty)
    }

    @Test("A connection gone, not bound to its project or reached over SSH stops the run; of no project, any goes")
    func refused() async throws {
        let (source, _) = try await Self.connections()
        let gone = Self.automation(tools: ["nowhere.search"])
        #expect(await source.stands(gone))
        let bound = Self.automation(tools: ["other.db.query"])
        #expect(await source.stands(bound))
        await #expect(throws: AutomationConnectionRefusal("other.db isn't bound to this automation's project")) {
            try await source.checkReach(of: bound)
        }
        let free = Self.automation(tools: ["secret(FREE)"])
        #expect(await source.stands(free))
        await #expect(throws: AutomationConnectionRefusal("FREE isn't bound to this automation's project")) {
            try await source.checkReach(of: free)
        }
        var none = Self.automation(tools: ["other.db.query", "secret(FREE)"])
        none.projectPath = nil
        #expect(await !source.stands(none))
        try await source.checkReach(of: none)
        let ssh = Self.automation(tools: ["prod.exec"])
        #expect(await source.stands(ssh))
        await #expect(throws: AutomationConnectionRefusal("prod is an SSH connection with no key on dev-2.")) {
            try await source.checkReach(of: ssh)
        }
        #expect(await !source.stands(Self.automation(tools: ["logs.search"])))
    }

    @Test("An SSH connection with a key on this server is its scripts' ssh; the key stays here")
    func sshWithAKeyHere() async throws {
        let (source, _) = try await Self.connections()
        let automation = Self.automation(tools: ["logs-box.exec", "prod.exec"])
        #expect(await source.sshNames(of: automation) == ["logs-box"])
        // An old secret_from of an SSH connection still gives its scripts ssh, nothing in the env.
        let old = Self.automation(tools: ["secret(logs-box)"])
        #expect(await source.sshNames(of: old) == ["logs-box"])
        // Its file tools alone run no command.
        let files = Self.automation(tools: ["logs-box.download", "logs-box.upload"])
        #expect(await source.sshNames(of: files).isEmpty)
        #expect(try await source.secrets(of: old).variables.isEmpty)

        let target = SSHTarget(
            host: "logs.example.com",
            port: 2222,
            user: "deploy",
            keyPath: "~/.ssh/logs_ed25519",
            machine: "dev-1",
            knownHosts: []
        )
        let request = target.request(
            key: PathKey.expandingTilde("~/.ssh/logs_ed25519", home: "/home/dev"),
            knownHosts: "/tmp/k",
            command: "tail -n 5 app.log",
            timeout: .seconds(5)
        )
        #expect(request.arguments.contains("/home/dev/.ssh/logs_ed25519"))
        #expect(request.arguments.contains("BatchMode=yes") && request.arguments.contains("StrictHostKeyChecking=yes"))
        #expect(request.arguments.contains("ServerAliveInterval=15"))
        #expect(request.arguments.contains("ServerAliveCountMax=3"))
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
        let secrets = try await source.secrets(of: Self.automation(tools: ["secret(billing.API_KEY)"]))
        #expect(secrets.variables == ["API_KEY": "k3y"] && secrets.hidden == ["k3y"])
        let launched = try await source.launch(
            "logs",
            environment: [
                "PATH": "/usr/bin", "GITHUB_TOKEN": "x", "DRAKKAR_AGENT_ID": "pane", "CLAUDECODE": "1", "PORT": "1",
            ]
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
