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
