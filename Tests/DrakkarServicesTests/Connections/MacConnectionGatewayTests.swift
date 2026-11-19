import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

/// The gateway of this Mac over a temporary folder: `srv`, a stdio server that answers calls with its `API_KEY`.
private struct GatewayFixture {
    static let primrose = "/Users/dev/Projects/primrose"
    static let shop = "/Users/dev/Projects/shop"

    let temp: TempFolder
    let keychain: FakeKeychain
    let config: ConnectionsConfig
    let gateway: MacConnectionGateway

    init(idleLimit: Duration = .seconds(600), processes: any ProcessRunner = SystemProcessRunner()) throws {
        temp = try TempFolder()
        keychain = FakeKeychain(items: ["srv/API_KEY": "first-key"])
        let support = AppSupportFolder(url: temp.url)
        config = ConnectionsConfig(folder: support, keychain: keychain)
        let client = MCPClient(
            timeout: .seconds(600),
            environment: { ["PATH": "/usr/bin:/bin"] },
            directory: temp.url
        )
        gateway = MacConnectionGateway(
            config: config,
            client: client,
            ssh: SSHConnectionRunner(folder: support, connections: config, processes: processes),
            journal: ConnectionCallJournal(folder: support),
            callLimit: .seconds(600),
            idleLimit: idleLimit
        )
    }

    func saveServer() async throws {
        let script = try FakeStdioServer.write(.calls, in: temp.url)
        let server = MCPStdioServer(command: script.path(percentEncoded: false), env: ["API_KEY": "${API_KEY}"])
        _ = try await config.saveFromForm(Connection(name: "srv", kind: .mcpStdio(server)), replacing: nil)
    }

    /// Saves `app`, an SSH host with a pasted key whose key is trusted, bound to `primrose`.
    func saveHost() async throws {
        try await keychain.store("KEY", for: "app/\(ConnectionSecrets.sshKeyName)")
        let server = SSHServer(host: "app.example", port: 22, user: "deploy", key: .stored)
        _ = try await config.saveFromForm(Connection(name: "app", kind: .ssh(server)), replacing: nil)
        let hosts = SSHKnownHosts(folder: AppSupportFolder(url: temp.url), processes: FakeProcessRunner())
        try hosts.confirm([SSHHostKey(line: "app.example ssh-ed25519 AAAA", fingerprint: "SHA256:x")])
        try await config.bind(connection: "app", to: ConnectionBinding(projects: [Self.primrose]))
    }

    var starts: Int {
        let text = (try? String(contentsOf: temp.url.appending(path: "starts"), encoding: .utf8)) ?? ""
        return text.count { $0 == "\n" }
    }
}

@Suite("This Mac's gateway: who may call, the server kept and started again with its key")
struct MacConnectionGatewayTests {
    @Test("An agent calls only what is bound to its project or to Scratch; nothing by default")
    func agentReach() async throws {
        let fixture = try GatewayFixture()
        try await fixture.saveServer()
        let primrose = ConnectionCaller.agent(.project(GatewayFixture.primrose))
        let refused = await fixture.gateway.call("srv", tool: "echo", arguments: [:], for: primrose)
        #expect(refused.isError)
        #expect(refused.text == "srv is not one of this project's connections: connection_list shows them.")
        #expect(fixture.starts == 0)

        try await fixture.config.bind(connection: "srv", to: ConnectionBinding(projects: [GatewayFixture.primrose]))
        let answer = await fixture.gateway.call("srv", tool: "echo", arguments: ["text": "hi"], for: primrose)
        #expect(!answer.isError)
        // The answer comes as the server gave it, nothing hidden.
        #expect(answer.text.hasPrefix("key first-key from "))
        let tools = try await fixture.gateway.tools(of: "srv", for: primrose)
        #expect(tools.map(\.name) == ["echo"])
        #expect(tools.first?.inputSchema["properties"]?["text"] != nil)

        let shop = await fixture.gateway.call(
            "srv",
            tool: "echo",
            arguments: [:],
            for: .agent(.project(GatewayFixture.shop))
        )
        #expect(shop.isError)
        let scratch = await fixture.gateway.call("srv", tool: "echo", arguments: [:], for: .agent(.scratch))
        #expect(scratch.isError)
        await fixture.gateway.stopAll()
    }

    @Test("Each call that reaches its server or fails to is kept with who called; a refused one is not")
    func callsAreKept() async throws {
        let fixture = try GatewayFixture()
        let journal = ConnectionCallJournal(folder: AppSupportFolder(url: fixture.temp.url))
        try await fixture.saveServer()
        let shop = ConnectionCaller.agent(.project(GatewayFixture.shop))
        _ = await fixture.gateway.call("srv", tool: "echo", arguments: [:], for: shop)
        #expect(journal.records().isEmpty)

        try await fixture.config.bind(connection: "srv", to: ConnectionBinding(projects: [GatewayFixture.shop]))
        _ = await fixture.gateway.call("srv", tool: "echo", arguments: ["text": "hi"], for: shop)
        #expect(journal.records()["srv"]?.failure == nil)
        #expect(journal.records()["srv"]?.caller == "claude in shop")

        let dead = MCPStdioServer(command: "no-such-program-here")
        let before = try #require(await fixture.config.snapshot().entry(named: "srv")?.current)
        _ = try await fixture.config.saveFromForm(Connection(name: "srv", kind: .mcpStdio(dead)), replacing: before)
        _ = await fixture.gateway.call("srv", tool: "echo", arguments: [:], for: shop)
        let failed = try #require(journal.records()["srv"])
        #expect(failed.failure?.short == "Didn't start: no-such-program-here not found")
        #expect(failed.failingSince == failed.at)
        await fixture.gateway.stopAll()
    }

    @Test("A command past its time reached the host, ending a failure; an ssh that did not start is one")
    func sshCommandTimeOut() async throws {
        let answers = Mutex<[Result<ProcessResult, ProcessError>]>([
            .success(
                ProcessResult(status: 255, stderr: Data("deploy@app.example: Permission denied (publickey).".utf8))
            ),
            .failure(.timedOut(executable: "/usr/bin/ssh")),
            .failure(.launchFailed(executable: "/usr/bin/ssh", reason: "Operation not permitted")),
        ])
        let processes = FakeProcessRunner { _ in try answers.withLock { $0.removeFirst() }.get() }
        let fixture = try GatewayFixture(processes: processes)
        let journal = ConnectionCallJournal(folder: AppSupportFolder(url: fixture.temp.url))
        try await fixture.saveHost()
        let primrose = ConnectionCaller.agent(.project(GatewayFixture.primrose))
        let command: [String: JSONValue] = ["command": "find / -name app.log"]

        _ = await fixture.gateway.call("app", tool: "exec", arguments: command, for: primrose)
        #expect(journal.records()["app"]?.failure?.cause == .keyNotAccepted)

        let slow = await fixture.gateway.call("app", tool: "exec", arguments: command, for: primrose)
        #expect(slow.isError)
        #expect(slow.text == "The command took longer than 600 seconds.")
        let reached = try #require(journal.records()["app"])
        #expect(reached.failure == nil)
        #expect(reached.failingSince == nil)

        let dead = await fixture.gateway.call("app", tool: "exec", arguments: command, for: primrose)
        #expect(dead.isError)
        let failed = try #require(journal.records()["app"]?.failure)
        #expect(failed.short == "ssh didn't start")
        #expect(failed.detail.hasPrefix("ssh could not run: "))
    }

    @Test("An automation calls only the tools it turned on")
    func automationTools() async throws {
        let fixture = try GatewayFixture()
        try await fixture.saveServer()
        let off = await fixture.gateway.call(
            "srv",
            tool: "echo",
            arguments: [:],
            for: .automation(tools: ["web-search"])
        )
        #expect(off.text == "srv is not turned on for this automation: connection_list shows them.")
        let other = await fixture.gateway.call(
            "srv",
            tool: "run",
            arguments: [:],
            for: .automation(tools: ["srv.echo"])
        )
        #expect(other.text.hasPrefix("srv.run is not turned on for this automation"))
        let on = await fixture.gateway.call("srv", tool: "echo", arguments: [:], for: .automation(tools: ["srv.echo"]))
        #expect(!on.isError)
        await fixture.gateway.stopAll()
    }

    @Test("The server is kept between calls, started again when its secret changes, and stopped when idle")
    func serverLife() async throws {
        let fixture = try GatewayFixture(idleLimit: .milliseconds(400))
        try await fixture.saveServer()
        try await fixture.config.bind(connection: "srv", to: ConnectionBinding(scratch: true))
        let caller = ConnectionCaller.agent(.scratch)
        let first = await fixture.gateway.call("srv", tool: "echo", arguments: [:], for: caller)
        let second = await fixture.gateway.call("srv", tool: "echo", arguments: [:], for: caller)
        #expect(first.text == second.text)
        #expect(fixture.starts == 1)
        #expect(await fixture.gateway.running == ["srv"])

        try await fixture.keychain.store("second-key", for: "srv/API_KEY")
        let changed = await fixture.gateway.call("srv", tool: "echo", arguments: [:], for: caller)
        #expect(!changed.isError)
        #expect(changed.text != first.text)
        #expect(fixture.starts == 2)

        #expect(await eventually { await fixture.gateway.running.isEmpty })
    }

    @Test("A plain secret is no server: the agent is told where it is")
    func plainSecret() async throws {
        let fixture = try GatewayFixture()
        _ = try await fixture.config.saveFromForm(try Connection.secret(name: "ZABBIX_TOKEN"), replacing: nil)
        try await fixture.config.bind(connection: "ZABBIX_TOKEN", to: ConnectionBinding(scratch: true))
        let answer = await fixture.gateway.call("ZABBIX_TOKEN", tool: "x", arguments: [:], for: .agent(.scratch))
        #expect(answer.isError)
        #expect(answer.text.contains("$ZABBIX_TOKEN"))
    }
}

@Suite("connection_call's arguments and what a server's answer gives the agent")
struct ConnectionCallToolTests {
    @Test("The request reads connection, tool and arguments, and refuses anything else")
    func request() throws {
        let read = try ConnectionCallTool.request(
            from: ["connection": "primrose.landing", "tool": "exec", "arguments": ["command": "uptime"]]
        ).get()
        #expect(read.connection == "primrose.landing" && read.tool == "exec")
        #expect(read.arguments["command"] == "uptime")
        #expect(throws: ConnectionCallRefusal.self) { try ConnectionCallTool.request(from: ["tool": "x"]).get() }
        #expect(throws: ConnectionCallRefusal.self) {
            try ConnectionCallTool.request(from: ["connection": "a", "tool": "b", "extra": 1]).get()
        }
        #expect(throws: ConnectionCallRefusal.self) {
            try ConnectionCallTool.request(from: ["connection": "a", "tool": "b", "arguments": "no"]).get()
        }
    }

    @Test("Text blocks join, anything else comes as JSON, isError stays")
    func result() {
        let result = ConnectionCallTool.result(
            of: [
                "content": [["type": "text", "text": "one"], ["type": "image", "mimeType": "image/png"]],
                "isError": true,
            ]
        )
        #expect(result.isError)
        #expect(result.text.hasPrefix("one\n{"))
    }
}
