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

/// Runs the command each `ssh` carries in a shell of this Mac, as if it were the host, its home `home`: what goes to and
/// comes from a copy, the files of the request included, is what a host would see.
private struct ShellAsHost: ProcessRunner {
    let home: URL

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        var shell = ProcessRequest(
            executable: "/bin/sh",
            arguments: ["-c", request.arguments.last ?? "false"],
            currentDirectory: home,
            environment: ["HOME": home.path(percentEncoded: false), "PATH": "/usr/bin:/bin"],
            timeout: request.timeout
        )
        shell.inheritsEnvironment = false
        shell.inputDescriptor = request.inputDescriptor
        shell.outputDescriptor = request.outputDescriptor
        return SystemProcessRunner().stream(shell)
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

    /// The names in `folder`: a part file left behind shows here.
    private static func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    }

    @Test("An SSH host offers exec, download and upload; an automation sees and calls only those it turned on")
    func sshTools() async throws {
        let fixture = try GatewayFixture(processes: FakeProcessRunner())
        try await fixture.saveHost()
        let folder = fixture.temp.url.path(percentEncoded: false)
        let primrose = ConnectionCaller.agent(.project(GatewayFixture.primrose), folder: folder)
        let tools = try await fixture.gateway.tools(of: "app", for: primrose)
        #expect(tools.map(\.name) == ["exec", "download", "upload"])
        #expect(try await fixture.gateway.listedTools(of: "app").count == 3)

        let automation = ConnectionCaller.automation(tools: ["app.exec"], folder: folder)
        #expect(try await fixture.gateway.tools(of: "app", for: automation).map(\.name) == ["exec"])
        let off = await fixture.gateway.call(
            "app",
            tool: "upload",
            arguments: ["local_path": "a", "remote_path": "a"],
            for: automation
        )
        #expect(off.text.hasPrefix("app.upload is not turned on for this automation"))

        let unknown = await fixture.gateway.call("app", tool: "scp", arguments: [:], for: primrose)
        #expect(unknown.text == "app has no tool scp: its tools are exec, download and upload.")
        let nowhere = await fixture.gateway.call(
            "app",
            tool: "download",
            arguments: ["local_path": "a", "remote_path": "a"],
            for: .agent(.project(GatewayFixture.primrose))
        )
        #expect(nowhere.isError)
    }

    @Test("download and upload stream a file over ssh and replace the destination only once it is whole")
    func sshCopies() async throws {
        let temp = try TempFolder()
        let home = try temp.folder("host")
        let task = try temp.folder("task")
        let fixture = try GatewayFixture(processes: ShellAsHost(home: home))
        try await fixture.saveHost()
        let agent = ConnectionCaller.agent(.project(GatewayFixture.primrose), folder: task.path(percentEncoded: false))
        let journal = ConnectionCallJournal(folder: AppSupportFolder(url: fixture.temp.url))
        // Bytes of every value, more than a pipe holds.
        let bytes = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        _ = try temp.folder("host/logs")
        try bytes.write(to: home.appending(path: "logs/app's log"))

        let down = await fixture.gateway.call(
            "app",
            tool: "download",
            arguments: ["remote_path": "~/logs/app's log", "local_path": "out/app.log"],
            for: agent
        )
        let local = task.appending(path: "out/app.log")
        #expect(down == MCPToolResult(text: "Downloaded 300000 bytes to \(local.path(percentEncoded: false))."))
        #expect(try Data(contentsOf: local) == bytes)
        #expect(journal.records()["app"]?.failure == nil)

        let missing = await fixture.gateway.call(
            "app",
            tool: "download",
            arguments: ["remote_path": "logs/none", "local_path": "out/app.log"],
            for: agent
        )
        #expect(missing.isError)
        #expect(missing.text.contains("No such file"))
        #expect(try Data(contentsOf: local) == bytes)
        #expect(try Self.names(in: task.appending(path: "out")) == ["app.log"])

        try temp.write("new settings\n", to: "task/app.conf")
        try temp.write("old settings\n", to: "host/etc/app conf")
        let up = await fixture.gateway.call(
            "app",
            tool: "upload",
            arguments: ["local_path": "app.conf", "remote_path": "etc/app conf"],
            for: agent
        )
        #expect(up == MCPToolResult(text: "Uploaded 13 bytes to app:etc/app conf."))
        #expect(try String(contentsOf: home.appending(path: "etc/app conf"), encoding: .utf8) == "new settings\n")
        #expect(try Self.names(in: home.appending(path: "etc")) == ["app conf"])

        let folder = await fixture.gateway.call(
            "app",
            tool: "upload",
            arguments: ["local_path": "app.conf", "remote_path": "etc"],
            for: agent
        )
        #expect(folder.isError)
        #expect(folder.text.contains("is a folder"))

        let outside = await fixture.gateway.call(
            "app",
            tool: "upload",
            arguments: ["local_path": "/etc/hosts", "remote_path": "x"],
            for: agent
        )
        #expect(outside.isError)
        #expect(outside.text.contains("outside the folders"))
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "x").path(percentEncoded: false)))
    }

    /// The mode bits of the file at `url`.
    private static func mode(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attributes[.posixPermissions] as? Int) ?? -1
    }

    @Test("A copy over a file keeps that file's mode, here and on the host")
    func sshCopiesKeepModes() async throws {
        let temp = try TempFolder()
        let home = try temp.folder("host")
        let task = try temp.folder("task")
        let fixture = try GatewayFixture(processes: ShellAsHost(home: home))
        try await fixture.saveHost()
        let agent = ConnectionCaller.agent(.project(GatewayFixture.primrose), folder: task.path(percentEncoded: false))
        let secrets = try temp.write("OLD=1\n", to: "task/.env")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: secrets.path(percentEncoded: false)
        )
        try temp.write("NEW=2\n", to: "host/.env")
        let script = try temp.write("old\n", to: "host/deploy.sh")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o750],
            ofItemAtPath: script.path(percentEncoded: false)
        )
        try temp.write("new\n", to: "task/deploy.sh")

        let down = await fixture.gateway.call(
            "app",
            tool: "download",
            arguments: ["remote_path": ".env", "local_path": ".env"],
            for: agent
        )
        #expect(!down.isError)
        #expect(try String(contentsOf: secrets, encoding: .utf8) == "NEW=2\n")
        #expect(try Self.mode(of: secrets) == 0o600)

        let up = await fixture.gateway.call(
            "app",
            tool: "upload",
            arguments: ["local_path": "deploy.sh", "remote_path": "deploy.sh"],
            for: agent
        )
        #expect(!up.isError)
        #expect(try String(contentsOf: script, encoding: .utf8) == "new\n")
        #expect(try Self.mode(of: script) == 0o750)
    }

    @Test("A link swapped in after the path was checked fails the copy and leads nowhere")
    func sshCopiesRefuseSwappedLinks() async throws {
        let temp = try TempFolder()
        let home = try temp.folder("host")
        let task = try temp.folder("task")
        let outside = try temp.folder("outside")
        let fixture = try GatewayFixture(processes: ShellAsHost(home: home))
        try await fixture.saveHost()
        let runner = SSHConnectionRunner(
            folder: AppSupportFolder(url: fixture.temp.url),
            connections: fixture.config,
            processes: ShellAsHost(home: home)
        )
        let own = task.path(percentEncoded: false).replacing(/\/$/, with: "")
        let folders = SSHLocalFolders(own: own, temporary: [])
        func asked(_ tool: String, _ local: String) throws -> SSHFileTool.Transfer {
            try SSHFileTool.transfer(
                tool,
                in: ["remote_path": "agent.plist", "local_path": .string(local)],
                most: .seconds(600),
                folders: folders,
                canonical: { PathKey.canonical(URL(filePath: $0)) }
            ).get()
        }
        try temp.write("<plist/>\n", to: "host/agent.plist")
        try temp.write("secret\n", to: "outside/key")
        _ = try temp.folder("task/d")
        try temp.write("mine\n", to: "task/f.txt")
        let download = try asked("download", "d/agent.plist")
        let upload = try asked("upload", "f.txt")

        // The agent swaps its folder and its file for links out while the call signs in.
        try FileManager.default.removeItem(at: task.appending(path: "d"))
        try FileManager.default.createSymbolicLink(at: task.appending(path: "d"), withDestinationURL: outside)
        try FileManager.default.removeItem(at: task.appending(path: "f.txt"))
        try FileManager.default.createSymbolicLink(
            at: task.appending(path: "f.txt"),
            withDestinationURL: outside.appending(path: "key")
        )

        await #expect(throws: SSHExecError.self) { _ = try await runner.transfer(connection: "app", download) }
        #expect(try Self.names(in: outside) == ["key"])
        await #expect(throws: SSHExecError.self) { _ = try await runner.transfer(connection: "app", upload) }
        let remote = home.appending(path: "agent.plist")
        #expect(try String(contentsOf: remote, encoding: .utf8) == "<plist/>\n")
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
