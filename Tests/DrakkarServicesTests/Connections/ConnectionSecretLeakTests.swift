import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// The hard rule of the Mac's connections in its engine: a value only goes in.
///
/// No answer of `connectionBook.*` or of `connection_*`, no event and no line of the log carries one, failures and
/// servers that echo the key included.
@Suite(.hangGuard)
struct ConnectionSecretLeakTests {
    /// The values the user's Keychain holds, one of them the key a server echoes back.
    private static let stored = "sk_leak_stored_7c1d"
    private static let typed = "sk_leak_typed_19ab"
    private static let staged = "sk_leak_staged_4e2f"
    private static let sshKey = "sk_leak_sshkey_88d0"
    private static let imported = "sk_leak_import_3b6a"
    private static let all = [stored, typed, staged, sshKey, imported]

    private static let box = Connection(name: "ops.box", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))

    @Test("No value reaches a client: not in an answer, an error, an event or the log")
    func noValueLeaves() async throws {
        let lines = KeptLog()
        let installed = LogBackends.installed
        LogBackends.install(lines)
        defer { LogBackends.install(installed) }
        let refusing = try await FakeHTTPServer { request in
            FakeHTTPServer.Response(status: 401, body: "bad key: \(request.headers["authorization"] ?? "")")
        }
        let failing = try await FakeHTTPServer { request in
            FakeHTTPServer.Response(status: 500, body: "boom with \(request.headers["authorization"] ?? "")")
        }
        let fixture = try await MacBookEngine()
        try await Self.fill(fixture, refusing: refusing, failing: failing)
        let told = Told()
        let following = Task {
            for try await delivery in await fixture.client.events([.connectionBook, .connections]) {
                told.add("\(delivery)")
            }
        }

        try await Self.callEveryBookMethod(fixture.book, fixture)
        try await Self.callEveryTool(fixture)
        #expect(await eventually { told.text.contains("refused") }, "the calls' news came")

        for value in Self.all {
            #expect(!fixture.received.contains(value), "\(value) went to the client")
            #expect(!told.text.contains(value), "\(value) was told")
            #expect(!lines.text.contains(value), "\(value) was logged")
        }
        #expect(!fixture.received.isEmpty)
        #expect(fixture.keychain.items.values.contains(Self.typed))
        #expect(fixture.keychain.items.values.contains(Self.staged))
        #expect(fixture.keychain.items.values.contains(Self.sshKey))
        #expect(fixture.keychain.items.values.contains(Self.imported))
        #expect(refusing.requests.contains { $0.headers["authorization"]?.contains(Self.stored) == true })
        #expect(failing.requests.contains { $0.headers["authorization"]?.contains(Self.stored) == true })
        following.cancel()
        await fixture.client.disconnect()
    }

    @Test("A value prints, dumps and reflects as nothing, alone and inside a call")
    func valuePrintsAsNothing() {
        let value = SecretValue(Self.typed)
        let call = ConnectionBookCall.setValues(connection: "OWN", values: ["OWN": value])
        var dumped = ""
        dump(call, to: &dumped)
        let printed = [
            "\(value)", String(reflecting: value), "\(call)", String(reflecting: call), dumped,
            "\(ConnectionAddition(connection: Connection(name: "N", kind: .secret), values: ["N": value]))",
            "\(SecretValuesBefore(connection: "OWN", secrets: ["OWN"], values: ["OWN": value]))",
        ]
        for text in printed { #expect(!text.contains(Self.typed), "\(text)") }
        #expect(Mirror(reflecting: value).children.isEmpty)
    }

    /// `OWN` with ``stored``; `refused` and `broken`, MCP servers that echo their key in a 401 and in a 500; ``box``;
    /// each bound to the project the agent works in.
    private static func fill(_ fixture: MacBookEngine, refusing: FakeHTTPServer, failing: FakeHTTPServer) async throws {
        func server(_ name: String, _ url: String) -> Connection {
            Connection(
                name: name,
                kind: .mcpHTTP(MCPHTTPServer(url: url, headers: ["Authorization": "Bearer ${TOKEN}"]))
            )
        }
        try await fixture.add(Connection(name: "OWN", kind: .secret), values: ["OWN": stored])
        try await fixture.add(server("refused", refusing.url), values: ["TOKEN": stored])
        try await fixture.add(server("broken", failing.url), values: ["TOKEN": stored])
        try await fixture.add(box, values: [SSHServer.keySecretName: stored])
        let binding = ConnectionBinding(projects: [MacBookEngine.root])
        for name in ["OWN", "refused", "broken", "ops.box"] {
            try await fixture.config.bind(connection: name, to: binding)
        }
    }

    private static func callEveryBookMethod(_ book: HostConnectionBook, _ fixture: MacBookEngine) async throws {
        _ = try await book.view()
        _ = try await book.secretsSet(["OWN": ["OWN"], "refused": ["TOKEN"], "ops.box": [SSHServer.keySecretName]])
        try await book.setValues(["OWN": SecretValue(typed)], in: "OWN")
        fixture.keychain.failStores(of: "OWN/OWN", with: .refusedByUser)
        _ = try? await book.setValues(["OWN": SecretValue(typed)], in: "OWN")
        fixture.keychain.failStores(of: "OWN/OWN", with: nil)

        let addition = ConnectionAddition(
            connection: Connection(name: "NEW", kind: .secret),
            values: ["NEW": .init(staged)]
        )
        try await book.commit(try await book.stage([addition]))
        _ = try? await book.stage([addition])
        let gone = ConnectionAddition(
            connection: Connection(name: "GONE", kind: .secret),
            values: ["GONE": .init(staged)]
        )
        try await book.takeBack(try await book.stage([gone]))
        _ = try? await book.commit(ConnectionStaging(id: UUID()))

        let keyValues = [SSHServer.keySecretName: SecretValue(sshKey)]
        try await book.takeBack(try await book.stageKey(keyValues, of: box, replacing: box))
        try await book.commit(try await book.stageKey(keyValues, of: box, replacing: box))
        fixture.keychain.failReads(of: "ops.box/\(SSHServer.keySecretName)")
        _ = try? await book.stageKey(keyValues, of: box, replacing: box)
        fixture.keychain.failReads(of: nil as String?)

        try await book.importConnection(
            Connection(name: "IMPORTED", kind: .secret),
            values: ["IMPORTED": .init(imported)]
        )
        _ = try? await book.importConnection(
            Connection(name: "IMPORTED", kind: .secret),
            values: ["IMPORTED": .init(imported)]
        )

        _ = try await book.save(Connection(name: "PLAIN", kind: .secret), replacing: nil)
        try await book.allow("PLAIN", shown: Connection(name: "PLAIN", kind: .secret))
        _ = try await book.rename("NEW", to: "NEWER")
        _ = try await book.addFolder("dev", moving: "NEWER")
        _ = try await book.renameFolder("dev", to: "prod")
        _ = try await book.file("prod.NEWER", in: nil)
        _ = try await book.move(.connection("NEWER"), to: ConnectionListPlace(folder: "prod"))
        _ = try await book.deleteFolder("prod")
        try await book.bind(.folder("ops"), to: ConnectionBinding(projects: [MacBookEngine.root]))
        _ = try await book.delete("NEWER")
        try await book.undoDelete("NEWER")
        _ = try await book.delete("IMPORTED")
        _ = try await book.noteCalls(
            ["OWN": ConnectionCallRecord(at: Date(), failure: nil, caller: "a test")],
            madeOn: nil
        )
        _ = try await book.view()
    }

    private static func callEveryTool(_ fixture: MacBookEngine) async throws {
        let client = fixture.client
        let place = AgentWorkspace(project: MacBookEngine.root, folder: MacBookEngine.root)
        _ = try await client.call(.agentPlace, AgentPlacement(agentID: "main", workspace: place))
        func tool(_ name: String, _ arguments: [String: JSONValue] = [:]) async throws {
            _ = try await client.agentTool(
                AgentToolParams(
                    agentID: "main",
                    tool: name,
                    arguments: arguments,
                    context: .pane(.connection(ConnectionToolFacts(users: [])))
                )
            )
        }
        try await tool(AutomationMCPTools.connectionList)
        try await tool(AutomationMCPTools.connectionCall, ["connection": "refused", "tool": "search"])
        try await tool(AutomationMCPTools.connectionCall, ["connection": "broken", "tool": "search"])
        try await tool(AutomationMCPTools.connectionCall, ["connection": "OWN", "tool": "x"])
        try await tool(AutomationMCPTools.connectionSave, ["name": "AGENTS", "kind": "secret"])
        try await tool(AutomationMCPTools.connectionDelete, ["name": "AGENTS"])
        try await tool(AutomationMCPTools.connectionList)
    }
}

/// Keeps every line logged, with its detail.
private final class KeptLog: LogBackend {
    private let lines = Mutex<[String]>([])

    func accepts(_ level: LogLevel, in category: LogCategory) -> Bool { true }

    func write(_ record: LogRecord) {
        lines.withLock { $0.append("\(record.message) \(record.detail ?? "")") }
    }

    var text: String { lines.withLock { $0.joined(separator: "\n") } }
}

/// What the events told, as text.
private final class Told: Sendable {
    private let lines = Mutex<[String]>([])

    func add(_ line: String) {
        lines.withLock { $0.append(line) }
    }

    var text: String { lines.withLock { $0.joined(separator: "\n") } }
}
