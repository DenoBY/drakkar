import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

private struct GatewayFixture {
    static let primrose = "/Users/dev/Projects/primrose"

    let temp: TempFolder
    let keychain: FakeKeychain
    let config: ConnectionsConfig
    let gateway: MachineConnectionGateway

    init(processes: any ProcessRunner) throws {
        temp = try TempFolder()
        keychain = FakeKeychain()
        let support = AppSupportFolder(url: temp.url)
        config = ConnectionsConfig(folder: support, keychain: keychain)
        gateway = .mac(
            config: config,
            client: MCPClient(directory: temp.url),
            ssh: SSHConnectionRunner(folder: support, connections: config, processes: processes),
            journal: ConnectionServices.callJournal(of: support),
            callLimit: .seconds(600)
        )
    }

    /// Saves `app`, an SSH host with a pasted key whose key is trusted, bound to `primrose`.
    func saveHost() async throws {
        try await keychain.store("KEY", for: "app/\(SSHServer.keySecretName)")
        let server = SSHServer(host: "app.example", port: 22, user: "deploy", key: .stored)
        _ = try await config.saveFromForm(Connection(name: "app", kind: .ssh(server)), replacing: nil)
        let hosts = SSHKnownHosts(folder: AppSupportFolder(url: temp.url), processes: FakeProcessRunner())
        try hosts.confirm([SSHHostKey(line: "app.example ssh-ed25519 AAAA", fingerprint: "SHA256:x")])
        try await config.bind(connection: "app", to: ConnectionBinding(projects: [Self.primrose]))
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

@Suite("This Mac's own part of the gateway: copies over its ssh")
struct MacConnectionGatewayTests {
    /// The names in `folder`: a part file left behind shows here.
    private static func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    }

    @Test("download and upload stream a file over ssh and replace the destination only once it is whole")
    func sshCopies() async throws {
        let temp = try TempFolder()
        let home = try temp.folder("host")
        let task = try temp.folder("task")
        let fixture = try GatewayFixture(processes: ShellAsHost(home: home))
        try await fixture.saveHost()
        let agent = ConnectionCaller.agent(.project(GatewayFixture.primrose), folder: task.path(percentEncoded: false))
        let journal = ConnectionServices.callJournal(of: AppSupportFolder(url: fixture.temp.url))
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
