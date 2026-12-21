import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarHost

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("A server's own part of the gateway: copies over its ssh, secrets in agents' environment")
struct ServerConnectionGatewayTests {
    private static let site = "/srv/site"

    /// `TOKEN` and `ops.TOKEN` clash in Scratch.
    private static func secretsStore() async throws -> ConnectionStore {
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        try await store.put(
            SyncedConnection(
                name: "TOKEN",
                definition: ["name": "TOKEN", "kind": "secret"],
                binding: .none
            )
        )
        try await store.put(
            SyncedConnection(
                name: "ops.TOKEN",
                definition: ["name": "ops.TOKEN", "kind": "secret"],
                binding: ConnectionBinding(projects: [Self.site + "/"])
            )
        )
        try await store.put(
            SyncedConnection(
                name: "ops.DB",
                definition: ["name": "ops.DB", "kind": "secret"],
                binding: ConnectionBinding(projects: [Self.site])
            )
        )
        try await store.putSecret(SecretKey(connection: "TOKEN", name: "TOKEN"), value: "t", stamp: "1")
        try await store.putSecret(SecretKey(connection: "ops.TOKEN", name: "TOKEN"), value: "o", stamp: "1")
        try await store.putSecret(SecretKey(connection: "ops.DB", name: "DB"), value: "db", stamp: "1")
        try await store.put(
            SyncedConnection(
                name: "ANTHROPIC_API_KEY",
                definition: ["name": "ANTHROPIC_API_KEY", "kind": "secret"],
                binding: .none
            )
        )
        try await store.putSecret(
            SecretKey(connection: "ANTHROPIC_API_KEY", name: "ANTHROPIC_API_KEY"),
            value: "sk",
            stamp: "1"
        )
        return store
    }

    /// Plays the host of a copy: a download's bytes go to the request's open file, an upload's file is read; then the
    /// next status, with stderr when not 0.
    private final class CopyHost: ProcessRunner {
        let bytes: Data
        private let statuses: Mutex<[Int32]>
        let commands = Mutex<[String]>([])
        let uploaded = Mutex<[Data]>([])

        init(bytes: Data, statuses: [Int32]) {
            self.bytes = bytes
            self.statuses = Mutex(statuses)
        }

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            commands.withLock { $0.append(request.arguments.last ?? "") }
            let status = statuses.withLock { $0.removeFirst() }
            // A broken copy leaves part of the file.
            let written = status == 0 ? bytes : bytes.prefix(3)
            if let file = request.outputDescriptor {
                _ = written.withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
            }
            if let file = request.inputDescriptor {
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while case let count = read(file, &buffer, buffer.count), count > 0 {
                    data.append(contentsOf: buffer.prefix(count))
                }
                uploaded.withLock { $0.append(data) }
            }
            return AsyncThrowingStream { continuation in
                if status != 0 { continuation.yield(.stderr(Data("Connection reset by 203.0.113.7 port 22\n".utf8))) }
                continuation.yield(.exited(status))
                continuation.finish()
            }
        }
    }

    @Test("download and upload go over the server's ssh, in the caller's folder, the file replaced only when whole")
    func sshCopies() async throws {
        let temp = try TempFolder()
        let task = try temp.folder("task")
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        try await store.put(
            SyncedConnection(
                name: "app",
                definition: ["name": "app", "kind": "ssh", "host": "app.example", "user": "deploy"],
                binding: ConnectionBinding(projects: [Self.site]),
                keyPath: "~/.ssh/app_ed25519",
                machine: "dev-1",
                knownHosts: ["app.example ssh-ed25519 AAAAC3Nza"]
            )
        )
        let host = CopyHost(bytes: Data("remote bytes\n".utf8), statuses: [0, 255, 0])
        let gateway = MachineConnectionGateway.server(
            connections: ServerAutomationConnections(store: store, program: "/bin/false", log: DrakkarLog.silent),
            processes: host,
            environment: ["PATH": "/usr/bin:/bin"],
            folder: temp.url,
            home: temp.url.path(percentEncoded: false),
            callLimit: .seconds(600)
        )
        let own = String(task.path(percentEncoded: false).dropLast())
        let site = ConnectionCaller.agent(.project(Self.site), folder: own)
        #expect(try await gateway.tools(of: "app", for: site).map(\.name) == ["exec", "download", "upload"])

        let local = try temp.write("old\n", to: "task/logs/app.log")
        #expect(chmod(local.path(percentEncoded: false), 0o600) == 0)
        let down = await gateway.call(
            "app",
            tool: "download",
            arguments: ["remote_path": "~/logs/app.log", "local_path": "logs/app.log"],
            for: site
        )
        #expect(down == MCPToolResult(text: "Downloaded 13 bytes to \(own)/logs/app.log."))
        var info = stat()
        #expect(stat(local.path(percentEncoded: false), &info) == 0 && info.st_mode & 0o777 == 0o600)
        #expect(host.commands.withLock { $0.last } == #"sh -c 'exec cat -- "$HOME"/logs/app.log'"#)

        let lost = await gateway.call(
            "app",
            tool: "download",
            arguments: ["remote_path": "/var/log/app.log", "local_path": "logs/app.log"],
            for: site
        )
        #expect(lost.isError)
        #expect(lost.text.contains(SSHFileTool.lostConnectionWords))
        let logs = task.appending(path: "logs").path(percentEncoded: false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: logs) == ["app.log"])
        #expect(FileManager.default.contents(atPath: "\(own)/logs/app.log") == Data("remote bytes\n".utf8))

        let up = await gateway.call(
            "app",
            tool: "upload",
            arguments: ["local_path": "logs/app.log", "remote_path": "/srv/app.log"],
            for: site
        )
        #expect(up == MCPToolResult(text: "Uploaded 13 bytes to app:/srv/app.log."))
        #expect(host.uploaded.withLock { $0 } == [Data("remote bytes\n".utf8)])
        #expect(host.commands.withLock { $0.last }?.contains("-eq 13 ]") == true)

        let outside = await gateway.call(
            "app",
            tool: "upload",
            arguments: ["local_path": "/etc/hosts", "remote_path": "/srv/hosts"],
            for: site
        )
        #expect(outside.isError)
        #expect(host.commands.withLock { $0.count } == 3)
        await gateway.stopAll()
    }

    @Test("A project's agents get the secrets bound to it, Scratch's every one but a sign-in; a clash, neither")
    func environment() async throws {
        let store = try await Self.secretsStore()
        let connections = ServerAutomationConnections(store: store, program: "/bin/false", log: DrakkarLog.silent)
        #expect(await connections.agentEnvironment(for: .scratch) == ["DB": "db"])
        #expect(await connections.agentEnvironment(for: .project(Self.site)) == ["DB": "db", "TOKEN": "o"])
        #expect(await connections.agentEnvironment(for: .project("/srv/other")).isEmpty)
    }
}
