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

@Suite("A server's gateway: who may call, the server kept and started again, secrets in agents' environment")
struct ServerConnectionGatewayTests {
    private static let site = "/srv/site"

    /// A server's copy: `srv`, a stdio server that answers calls with its `KEY`, bound to `/srv/site`; plain secrets
    /// `TOKEN` bound to Scratch and to the site, and `ops.TOKEN` bound to the site too, which clash there.
    private static func gateway(in folder: URL) async throws -> (ServerConnectionGateway, ConnectionStore) {
        let script = folder.appending(path: "srv.sh")
        let text = #"""
            #!/bin/sh
            echo x >> "$(dirname "$0")/starts"
            reply() { printf '{"jsonrpc":"2.0","id":%s,"result":%s}\n' "$id" "$1"; }
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
              case "$line" in
                *initialized*) ;;
                *initialize*) reply '{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"f","version":"1"}}' ;;
                *tools*list*) reply '{"tools":[{"name":"echo","inputSchema":{"type":"object"}}]}' ;;
                *tools*call*) reply "{\"content\":[{\"type\":\"text\",\"text\":\"key $KEY\"}]}" ;;
              esac
            done

            """#
        try Data(text.utf8).write(to: script)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: script.path(percentEncoded: false)
        )
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        try await store.put(
            SyncedConnection(
                name: "srv",
                definition: [
                    "name": "srv", "kind": "mcp",
                    "server": ["command": .string(script.path(percentEncoded: false)), "env": ["KEY": "${KEY}"]],
                ],
                binding: ConnectionBinding(projects: [Self.site])
            )
        )
        try await store.put(
            SyncedConnection(
                name: "TOKEN",
                definition: ["name": "TOKEN", "kind": "secret"],
                binding: ConnectionBinding(projects: [Self.site], scratch: true)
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
        try await store.putSecret(SecretKey(connection: "srv", name: "KEY"), value: "k-one", stamp: "1")
        try await store.putSecret(SecretKey(connection: "TOKEN", name: "TOKEN"), value: "t", stamp: "1")
        try await store.putSecret(SecretKey(connection: "ops.TOKEN", name: "TOKEN"), value: "o", stamp: "1")
        try await store.putSecret(SecretKey(connection: "ops.DB", name: "DB"), value: "db", stamp: "1")
        let connections = ServerAutomationConnections(store: store, program: "/bin/false", log: DrakkarLog.silent)
        let gateway = ServerConnectionGateway(
            connections: connections,
            processes: TestProcesses(),
            environment: ["PATH": "/usr/bin:/bin"],
            folder: folder,
            home: folder.path(percentEncoded: false),
            callLimit: .seconds(600)
        )
        return (gateway, store)
    }

    @Test("Only the agents of its project call it; the key is filled in, the answer comes as the server gave it")
    func agentReach() async throws {
        let temp = try TempFolder()
        let (gateway, store) = try await Self.gateway(in: temp.url)
        let refused = await gateway.call("srv", tool: "echo", arguments: [:], for: .agent(.scratch))
        #expect(refused.isError && refused.text.hasPrefix("srv is not one of this project's connections"))
        let answer = await gateway.call("srv", tool: "echo", arguments: [:], for: .agent(.project(Self.site + "/")))
        #expect(!answer.isError)
        #expect(answer.text == "key k-one")
        #expect(try await gateway.tools(of: "srv", for: .agent(.project(Self.site))).map(\.name) == ["echo"])

        // A new value starts the server again.
        try await store.putSecret(SecretKey(connection: "srv", name: "KEY"), value: "k-two", stamp: "2")
        _ = await gateway.call("srv", tool: "echo", arguments: [:], for: .agent(.project(Self.site)))
        let starts = try String(contentsOf: temp.url.appending(path: "starts"), encoding: .utf8)
        #expect(starts.count { $0 == "\n" } == 2)
        await gateway.stopAll()
        #expect(await gateway.running.isEmpty)
    }

    @Test("A call that reaches its server or fails to goes in the machine's journal, values hidden; a refusal not")
    func journal() async throws {
        let temp = try TempFolder()
        let (_, store) = try await Self.gateway(in: temp.url)
        // A server that writes its key to stderr and exits with 3 before it answers.
        let script = temp.url.appending(path: "broken.sh")
        try Data("#!/bin/sh\necho \"no luck with $KEY\" >&2\nexit 3\n".utf8).write(to: script)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: script.path(percentEncoded: false)
        )
        try await store.put(
            SyncedConnection(
                name: "broken",
                definition: [
                    "name": "broken", "kind": "mcp",
                    "server": ["command": .string(script.path(percentEncoded: false)), "env": ["KEY": "${KEY}"]],
                ],
                binding: ConnectionBinding(projects: [Self.site])
            )
        )
        try await store.putSecret(SecretKey(connection: "broken", name: "KEY"), value: "b-secret", stamp: "1")
        let journal = ServerConnectionCalls(inMachineFolder: temp.url.appending(path: "machine"), log: .silent)
        let gateway = ServerConnectionGateway(
            connections: ServerAutomationConnections(store: store, program: "/bin/false", log: DrakkarLog.silent),
            processes: TestProcesses(),
            environment: ["PATH": "/usr/bin:/bin"],
            folder: temp.url,
            home: temp.url.path(percentEncoded: false),
            journal: journal,
            callLimit: .seconds(600)
        )
        let site = ConnectionCaller.agent(.project(Self.site))

        _ = await gateway.call("broken", tool: "echo", arguments: [:], for: .agent(.scratch))
        #expect(journal.records().isEmpty)

        let failed = await gateway.call("broken", tool: "echo", arguments: [:], for: site)
        #expect(failed.isError)
        let record = try #require(journal.records()["broken"])
        #expect(record.failure?.cause == .exited(code: 3))
        #expect(record.failure?.output == "no luck with ••••")
        #expect(record.caller == "\(AgentKind.defaultAgent.name) in site")
        #expect(record.failingSince == record.at)

        _ = await gateway.call("srv", tool: "echo", arguments: [:], for: .automation(tools: ["srv.echo"]))
        let reached = try #require(journal.records()["srv"])
        #expect(reached.failure == nil)
        #expect(reached.caller == "an automation")
        await gateway.stopAll()
    }

    /// Answers each `ssh` with the next of its answers, starting nothing.
    private final class SSHAnswers: ProcessRunner {
        private let answers: Mutex<[Result<ProcessResult, ProcessError>]>

        init(_ answers: [Result<ProcessResult, ProcessError>]) {
            self.answers = Mutex(answers)
        }

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            let answer = answers.withLock { $0.removeFirst() }
            return AsyncThrowingStream { continuation in
                switch answer {
                case .success(let result):
                    continuation.yield(.stderr(result.stderr))
                    continuation.yield(.exited(result.status))
                    continuation.finish()
                case .failure(let error):
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    @Test("A command past its time reached the host, ending a failure; an ssh that did not start is one")
    func sshCommandTimeOut() async throws {
        let temp = try TempFolder()
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        try await store.put(
            SyncedConnection(
                name: "primrose.app",
                definition: ["name": "primrose.app", "kind": "ssh", "host": "app.example", "user": "deploy"],
                binding: ConnectionBinding(projects: [Self.site]),
                keyPath: "~/.ssh/app_ed25519",
                machine: "dev-1",
                knownHosts: ["app.example ssh-ed25519 AAAAC3Nza"]
            )
        )
        let denied = Data("deploy@app.example: Permission denied (publickey).".utf8)
        let journal = ServerConnectionCalls(inMachineFolder: temp.url.appending(path: "machine"), log: .silent)
        let gateway = ServerConnectionGateway(
            connections: ServerAutomationConnections(store: store, program: "/bin/false", log: DrakkarLog.silent),
            processes: SSHAnswers([
                .success(ProcessResult(status: 255, stderr: denied)),
                .failure(.timedOut(executable: "ssh")),
                .failure(.executableNotFound("ssh")),
            ]),
            environment: ["PATH": "/usr/bin:/bin"],
            folder: temp.url,
            home: temp.url.path(percentEncoded: false),
            journal: journal,
            callLimit: .seconds(600)
        )
        let site = ConnectionCaller.agent(.project(Self.site))
        let command: [String: JSONValue] = ["command": "find / -name app.log"]

        _ = await gateway.call("primrose.app", tool: "exec", arguments: command, for: site)
        #expect(journal.records()["primrose.app"]?.failure?.cause == .keyNotAccepted)

        let slow = await gateway.call("primrose.app", tool: "exec", arguments: command, for: site)
        #expect(slow.isError)
        #expect(slow.text == "The command took longer than 600 seconds.")
        let reached = try #require(journal.records()["primrose.app"])
        #expect(reached.failure == nil)
        #expect(reached.failingSince == nil)

        _ = await gateway.call("primrose.app", tool: "exec", arguments: command, for: site)
        let failed = try #require(journal.records()["primrose.app"]?.failure)
        #expect(failed.short == "Didn't start: ssh not found")
        await gateway.stopAll()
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
        let gateway = ServerConnectionGateway(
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

    @Test("A link swapped in after the path was checked fails the copy and leads nowhere")
    func sshCopiesRefuseSwappedLinks() async throws {
        let temp = try TempFolder()
        let task = try temp.folder("task")
        let outside = try temp.folder("outside")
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
        let connections = ServerAutomationConnections(store: store, program: "/bin/false", log: DrakkarLog.silent)
        let host = CopyHost(bytes: Data("<plist/>\n".utf8), statuses: [0, 0])
        let folders = SSHLocalFolders(own: String(task.path(percentEncoded: false).dropLast()), temporary: [])
        func asked(_ tool: String, _ local: String) throws -> SSHFileTool.Transfer {
            try SSHFileTool.transfer(
                tool,
                in: ["remote_path": "agent.plist", "local_path": .string(local)],
                most: .seconds(600),
                folders: folders,
                canonical: SSHLocalCopy.canonical
            ).get()
        }
        _ = try temp.folder("task/d")
        try temp.write("secret\n", to: "outside/key")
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

        let home = temp.url.path(percentEncoded: false)
        let down = await connections.transfer("app", download, processes: host, home: home)
        #expect(throws: SSHExecFailure.self) { try down.get() }
        let outsideNames = try FileManager.default.contentsOfDirectory(atPath: outside.path(percentEncoded: false))
        #expect(outsideNames == ["key"])
        let up = await connections.transfer("app", upload, processes: host, home: home)
        #expect(throws: SSHExecFailure.self) { try up.get() }
        #expect(host.commands.withLock { $0.isEmpty })
    }

    @Test("An automation calls only the tools it turned on")
    func automation() async throws {
        let temp = try TempFolder()
        let (gateway, _) = try await Self.gateway(in: temp.url)
        let off = await gateway.call("srv", tool: "echo", arguments: [:], for: .automation(tools: []))
        #expect(off.isError)
        let on = await gateway.call("srv", tool: "echo", arguments: [:], for: .automation(tools: ["srv.echo"]))
        #expect(!on.isError)
        await gateway.stopAll()
    }

    @Test("Agents start with the secrets bound to them; two of one name clash and neither goes")
    func environment() async throws {
        let temp = try TempFolder()
        let (_, store) = try await Self.gateway(in: temp.url)
        let connections = ServerAutomationConnections(store: store, program: "/bin/false", log: DrakkarLog.silent)
        #expect(await connections.agentEnvironment(for: .scratch) == ["TOKEN": "t"])
        #expect(await connections.agentEnvironment(for: .project(Self.site)) == ["DB": "db"])
        #expect(await connections.agentEnvironment(for: .project("/srv/other")).isEmpty)
    }
}
