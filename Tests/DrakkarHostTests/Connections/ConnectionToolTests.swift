import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// The connection tools the engine answers for this Mac's window: an agent of a project lists, calls and changes only
/// what is bound to its project alone, Scratch every connection; a name it can't reach is refused unnamed, and a copy
/// of the Mac's changes nothing.
@Suite("The engine's connection tools", .hangGuard)
struct ConnectionToolTests {
    private static let root = "/Users/u/shop"
    private static let other = "/Users/u/zebra"

    /// The engine with the book as its Mac's connections, the agent `main` placed in the project at ``root``.
    private struct Fixture {
        let host: InProcessHost
        let client: HostClient
        let book: MemoryConnectionsBook

        init(_ book: MemoryConnectionsBook) async throws {
            self.book = book
            host = InProcessHost(ownConnections: book)
            client = HostClient(
                identity: HostClient.Identity(
                    build: "test-build",
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                )
            )
            _ = try await client.connect(over: await host.connect())
            let place = AgentWorkspace(project: ConnectionToolTests.root, folder: ConnectionToolTests.root + "/ws")
            _ = try await client.call(.agentPlace, AgentPlacement(agentID: "main", workspace: place))
        }

        /// Calls `tool` as this Mac's window does for the agent of `main`.
        func call(
            _ tool: String,
            _ arguments: [String: JSONValue] = [:],
            users: [ConnectionUser]? = []
        ) async throws -> AgentToolAnswer {
            let facts = ConnectionToolFacts(users: users)
            return try await client.agentTool(
                AgentToolParams(agentID: "main", tool: tool, arguments: arguments, context: .pane(.connection(facts)))
            )
        }

        /// Calls `tool` as this Mac's window does for the agent of its Scratch.
        func scratch(_ tool: String, _ arguments: [String: JSONValue] = [:]) async throws -> AgentToolAnswer {
            let facts = ConnectionToolFacts(users: [])
            return try await client.agentTool(
                AgentToolParams(
                    agentID: "scratch",
                    tool: tool,
                    arguments: arguments,
                    context: .scratch(.connection(facts, folder: "/Users/u/scratch"))
                )
            )
        }
    }

    private static func secret(_ name: String) -> Connection {
        Connection(name: name, kind: .secret)
    }

    /// `OWN` bound to the project, `ops.web` an SSH host in the folder `ops` bound to it, `SHARED` bound to it and
    /// another project, `ZEBRA` only to the other, `FREE` to no one, `logs` a server bound to the project.
    private static func book(changes: Bool = true) -> MemoryConnectionsBook {
        let logs = Connection(
            name: "logs",
            kind: .mcpStdio(MCPStdioServer(command: "logs-server", env: ["TOKEN": "${LOGS_TOKEN}"]))
        )
        let web = Connection(name: "ops.web", kind: .ssh(SSHServer(host: "198.51.100.2", user: "deploy", key: .stored)))
        let own = ConnectionBinding(projects: [root])
        return MemoryConnectionsBook(
            [secret("OWN"), web, secret("SHARED"), secret("ZEBRA"), secret("FREE"), logs],
            bindings: ConnectionBindings(
                folders: ["ops": own],
                connections: [
                    "OWN": ConnectionBinding(projects: [root + "/"]),
                    "SHARED": ConnectionBinding(projects: [root, other]),
                    "ZEBRA": ConnectionBinding(projects: [other]),
                    "logs": own,
                ]
            ),
            values: [SecretKey(connection: "OWN", name: "OWN")],
            changes: changes
        )
    }

    private static func json(_ answer: AgentToolAnswer) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(answer.text.utf8))) ?? .null
    }

    private static func names(_ answer: AgentToolAnswer) -> [String] {
        json(answer)["connections"]?.arrayValue?.compactMap { $0["connection"]?.stringValue } ?? []
    }

    @Test("An agent of a project lists what is bound to it, in the user's order, with set secrets and no value")
    func listsItsProjects() async throws {
        let fixture = try await Fixture(Self.book())
        let listed = try await fixture.call(AutomationMCPTools.connectionList)
        #expect(!listed.isError, "\(listed.text)")
        #expect(Self.names(listed) == ["OWN", "SHARED", "logs", "ops.web"], "\(listed.text)")
        #expect(!listed.text.contains("ZEBRA") && !listed.text.contains("FREE"), "\(listed.text)")
        let items = Self.json(listed)["connections"]?.arrayValue ?? []
        let own = try #require(items.first)
        #expect(own["kind"]?.stringValue == "secret" && own["env"]?.stringValue == "OWN")
        #expect(own["waits_for_allow"] == .bool(false))
        #expect(own["secrets"] == [["name": "OWN", "set": true]], "\(listed.text)")
        let logs = try #require(items.first { $0["connection"]?.stringValue == "logs" })
        #expect(logs["kind"]?.stringValue == "mcp" && logs["command"]?.stringValue == "logs-server")
        #expect(logs["secrets"] == [["name": "LOGS_TOKEN", "set": false]], "\(listed.text)")
        #expect(logs["tools_problem"]?.stringValue == "No connections here.", "\(listed.text)")
        let web = try #require(items.last)
        #expect(web["folder"]?.stringValue == "ops" && web["host"]?.stringValue == "198.51.100.2")
        #expect(web["user"]?.stringValue == "deploy" && web["port"]?.intValue == 22, "\(listed.text)")
    }

    @Test("Scratch lists every connection")
    func scratchListsEvery() async throws {
        let fixture = try await Fixture(Self.book())
        let listed = try await fixture.scratch(AutomationMCPTools.connectionList)
        #expect(Set(Self.names(listed)) == ["OWN", "SHARED", "ZEBRA", "FREE", "logs", "ops.web"], "\(listed.text)")
    }

    @Test("A call goes through the machine's gateway; arguments that name no connection are refused")
    func callsThroughTheGateway() async throws {
        let fixture = try await Fixture(Self.book())
        let called = try await fixture.call(AutomationMCPTools.connectionCall, ["connection": "logs", "tool": "x"])
        #expect(called.isError && called.text == "No connections here.", "\(called.text)")
        let empty = try await fixture.call(AutomationMCPTools.connectionCall, [:])
        #expect(empty.isError && empty.text.contains("connection"), "\(empty.text)")
    }

    @Test("A new connection waits for Allow, bound to the agent's project, its secrets to set named")
    func savesANewOneBoundToItsProject() async throws {
        let fixture = try await Fixture(Self.book())
        let saved = try await fixture.call(
            AutomationMCPTools.connectionSave,
            [
                "name": "stripe", "kind": "mcp",
                "server": ["url": "https://mcp.example.com/mcp", "headers": ["Authorization": "Bearer ${STRIPE_KEY}"]],
            ]
        )
        #expect(!saved.isError, "\(saved.text)")
        let json = Self.json(saved)
        #expect(json["connection"]?.stringValue == "stripe" && json["waits_for_allow"] == .bool(true))
        #expect(json["secrets_not_set"] == ["STRIPE_KEY"], "\(saved.text)")
        #expect(json["note"]?.stringValue?.contains("Ask the user to set STRIPE_KEY there") == true, "\(saved.text)")
        let snapshot = fixture.book.snapshotNow
        #expect(snapshot.bindings.own("stripe") == ConnectionBinding(projects: [Self.root]))
        #expect(fixture.book.state.withLock { $0.proposed.map(\.place) } == ["shop"])
    }

    @Test("A save into another project's folder, of a shared connection or under a name it can't see is refused")
    func refusesWhatItMayNotChange() async throws {
        let fixture = try await Fixture(Self.book())
        fixture.book.state.withLock {
            $0.snapshot.folders.append(ConnectionFolder(name: "billing"))
            $0.snapshot.bindings = $0.snapshot.bindings.binding(
                folder: "billing",
                to: ConnectionBinding(projects: [Self.other])
            )
        }
        let foreign = try await fixture.call(
            AutomationMCPTools.connectionSave,
            ["name": "TOKEN", "kind": "secret", "folder": "billing"]
        )
        #expect(foreign.isError && foreign.text.hasPrefix("billing is a folder of another project"), "\(foreign.text)")
        let shared = try await fixture.call(AutomationMCPTools.connectionSave, ["name": "SHARED", "kind": "secret"])
        #expect(
            shared.text
                == "SHARED is shared beyond this project: only the user changes it, in Settings › Connections."
        )
        // A folder named like a connection outside folders, which it can't see.
        let hidden = try await fixture.call(
            AutomationMCPTools.connectionSave,
            ["name": "zebra.TOKEN", "kind": "secret"]
        )
        #expect(hidden.isError && hidden.text.contains("a connection you, the agent, can't see"), "\(hidden.text)")
        #expect(!hidden.text.contains("ZEBRA"))
        let ownKey = try await fixture.call(
            AutomationMCPTools.connectionSave,
            ["name": "deploy", "kind": "mcp", "server": ["command": "deploy", "env": ["KEY": "${SSH_PRIVATE_KEY}"]]]
        )
        #expect(ownKey.isError && ownKey.text.contains("SSH_PRIVATE_KEY"), "\(ownKey.text)")
        #expect(fixture.book.state.withLock { $0.proposed.isEmpty })
    }

    @Test("A rename keeps the connection's binding and says so; a folder that is there in any case takes it")
    func renamesAndFiles() async throws {
        let fixture = try await Fixture(Self.book())
        let renamed = try await fixture.call(
            AutomationMCPTools.connectionSave,
            ["name": "OWN", "new_name": "MINE", "kind": "secret"]
        )
        #expect(!renamed.isError, "\(renamed.text)")
        #expect(Self.json(renamed)["renamed_from"]?.stringValue == "OWN", "\(renamed.text)")
        #expect(Self.json(renamed)["waits_for_allow"] == .bool(false), "\(renamed.text)")
        let filed = try await fixture.call(
            AutomationMCPTools.connectionSave,
            ["name": "PAGER", "kind": "secret", "folder": "OPS"]
        )
        #expect(Self.json(filed)["connection"]?.stringValue == "ops.PAGER", "\(filed.text)")
        #expect(Self.json(filed)["folder"]?.stringValue == "ops", "\(filed.text)")
        // Its folder gives it to the project: no binding of its own.
        #expect(fixture.book.snapshotNow.bindings.own("ops.PAGER") == .none)
    }

    @Test("A delete of what automations use names its project's and counts the rest; unread automations wait")
    func deletesOnlyWhatNothingUses() async throws {
        let fixture = try await Fixture(Self.book())
        let users = [
            ConnectionUser(name: "nightly", projectPath: Self.root + "/"),
            ConnectionUser(name: "billing", projectPath: Self.other),
            ConnectionUser(name: "loose", projectPath: nil),
        ]
        let used = try await fixture.call(AutomationMCPTools.connectionDelete, ["name": "OWN"], users: users)
        #expect(
            used.text
                == "OWN is used by nightly, 2 automations of other projects or none: ask the user to delete it in "
                + "Settings › Connections, or change those automations first.",
            "\(used.text)"
        )
        let reading = try await fixture.call(AutomationMCPTools.connectionDelete, ["name": "OWN"], users: nil)
        #expect(reading.text == "Drakkar is still reading the automations. Try again in a moment.")
        let unseen = try await fixture.call(AutomationMCPTools.connectionDelete, ["name": "ZEBRA"])
        #expect(unseen.text == "There is no such connection: connection_list shows them.")
        let deleted = try await fixture.call(AutomationMCPTools.connectionDelete, ["name": "OWN"])
        #expect(!deleted.isError && Self.json(deleted)["deleted"] == .bool(true), "\(deleted.text)")
        #expect(fixture.book.state.withLock { $0.removed } == ["OWN"])
    }

    @Test("A copy of the Mac's connections changes nothing: save and delete say only the Mac does")
    func aCopyChangesNothing() async throws {
        let fixture = try await Fixture(Self.book(changes: false))
        let saved = try await fixture.call(AutomationMCPTools.connectionSave, ["name": "NEW", "kind": "secret"])
        #expect(saved.isError && saved.text == ConnectionToolRules.onlyOnTheMac)
        let deleted = try await fixture.call(AutomationMCPTools.connectionDelete, ["name": "OWN"])
        #expect(deleted.isError && deleted.text == ConnectionToolRules.onlyOnTheMac)
    }

    @Test("A window's call without the connection facts gets no connection tool")
    func aWindowNeedsTheFacts() async throws {
        let fixture = try await Fixture(Self.book())
        let answer = try await fixture.client.agentTool(
            AgentToolParams(agentID: "main", tool: AutomationMCPTools.connectionList, arguments: [:], context: .agent)
        )
        #expect(answer.isError && answer.text == DrakkarMCPTools.noTool(AutomationMCPTools.connectionList))
    }
}
