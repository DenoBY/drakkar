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

        init(_ book: MemoryConnectionsBook, role: HostEngine.Role = .userMac) async throws {
            self.book = book
            host = InProcessHost(role: role, book: book)
            client = HostClient(
                identity: HostClient.Identity(
                    build: "test-build",
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                )
            )
            _ = try await client.connect(over: await host.connect())
            try await place("main", folder: ConnectionToolTests.root + "/ws")
        }

        /// Places the agent `agentID` in the project at ``root``, its tab's folder `folder`.
        func place(_ agentID: String, folder: String) async throws {
            let place = AgentWorkspace(project: ConnectionToolTests.root, folder: folder)
            _ = try await client.call(.agentPlace, AgentPlacement(agentID: agentID, workspace: place))
        }

        /// Calls `tool` as this Mac's window does for the agent of `agentID`, `main` by default.
        func call(
            _ tool: String,
            _ arguments: [String: JSONValue] = [:],
            users: [ConnectionUser]? = [],
            as agentID: String = "main",
            place: String? = nil
        ) async throws -> AgentToolAnswer {
            let facts = ConnectionToolFacts(users: users, place: place)
            return try await client.agentTool(
                AgentToolParams(agentID: agentID, tool: tool, arguments: arguments, context: .pane(.connection(facts)))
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
    private static func book() -> MemoryConnectionsBook {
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
            values: [SecretKey(connection: "OWN", name: "OWN")]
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

    @Test("A server takes no window's word that the caller is its Scratch's agent: it has no connection tool")
    func aServerRefusesAWindowsScratch() async throws {
        let fixture = try await Fixture(Self.book(), role: .server)
        for tool in [AutomationMCPTools.connectionList, AutomationMCPTools.connectionCall] {
            let answer = try await fixture.scratch(tool)
            #expect(answer.isError && answer.text == DrakkarMCPTools.noTool(tool), "\(answer.text)")
        }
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
        #expect(fixture.book.state.withLock { $0.askedBy.map(\.place) } == ["shop"])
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
        #expect(fixture.book.state.withLock { $0.askedBy.isEmpty })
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
    }

    @Test("A delete waits for Allow while the connection works; one an agent added that never worked goes now")
    func deletes() async throws {
        let fixture = try await Fixture(Self.book())
        let asked = try await fixture.call(AutomationMCPTools.connectionDelete, ["name": "OWN"])
        #expect(!asked.isError && Self.json(asked)["deleted"] == .bool(false), "\(asked.text)")
        #expect(Self.json(asked)["waits_for_allow"] == .bool(true))
        #expect(Self.json(asked)["note"]?.stringValue?.hasPrefix("Not changed yet:") == true, "\(asked.text)")
        #expect(fixture.book.snapshotNow.entry(named: "OWN")?.allowed != nil)
        let listed = try await fixture.call(AutomationMCPTools.connectionList)
        let own = Self.json(listed)["connections"]?.arrayValue?.first
        #expect(own?["change_waiting_for_allow"] == "deletion" && own?["kind"] == "secret", "\(listed.text)")

        _ = try await fixture.call(AutomationMCPTools.connectionSave, ["name": "NEW", "kind": "secret"])
        let gone = try await fixture.call(AutomationMCPTools.connectionDelete, ["name": "NEW"])
        #expect(Self.json(gone)["deleted"] == .bool(true), "\(gone.text)")
        #expect(fixture.book.state.withLock { $0.removed } == ["NEW"])
    }

    @Test("A change waits while what works stays, the list showing both; the client is told the agent's pane")
    func changeWaits() async throws {
        let fixture = try await Fixture(Self.book())
        var deliveries = await fixture.client.events([.connectionBook]).makeAsyncIterator()
        _ = try await deliveries.next()
        func save(_ command: String) async throws -> AgentToolAnswer {
            try await fixture.call(
                AutomationMCPTools.connectionSave,
                ["name": "logs", "kind": "mcp", "server": ["command": .string(command)]],
                place: "shop · main"
            )
        }
        let saved = try await save("logs-2")
        #expect(Self.json(saved)["waits_for_allow"] == .bool(true), "\(saved.text)")
        #expect(Self.json(saved)["note"]?.stringValue?.hasPrefix("Not changed yet:") == true, "\(saved.text)")
        #expect(Self.json(saved)["secrets_not_set"] == [], "\(saved.text)")
        let request = try #require(fixture.book.snapshotNow.requests.first)
        #expect(request.author.place == "shop · main")
        guard case .event(let event)? = try await deliveries.next(), case .connectionsChanged(let told) = event.body
        else {
            Issue.record("No change was told")
            return
        }
        #expect(told.asked == AgentRequestNews(request: request.id, agentID: "main"))

        let listed = try await fixture.call(AutomationMCPTools.connectionList)
        let items = Self.json(listed)["connections"]?.arrayValue ?? []
        let logs = try #require(items.first { $0["connection"]?.stringValue == "logs" })
        #expect(logs["command"] == "logs-server" && logs["waits_for_allow"] == .bool(true), "\(listed.text)")
        #expect(
            logs["change_waiting_for_allow"] == ["kind": "mcp", "command": "logs-2", "secrets": []],
            "\(listed.text)"
        )

        _ = try await save("logs-2")
        guard case .event(let again)? = try await deliveries.next(), case .connectionsChanged(let same) = again.body
        else {
            Issue.record("No change was told")
            return
        }
        #expect(same.asked == nil && fixture.book.snapshotNow.requests == [request])
    }

    @Test("A pane that leaves its place while a save or delete waits changes nothing", arguments: [true, false])
    func aPaneThatLeftChangesNothing(saves: Bool) async throws {
        let fixture = try await Fixture(Self.book())
        let client = fixture.client
        if !saves {
            _ = try await fixture.call(AutomationMCPTools.connectionSave, ["name": "ADDED", "kind": "secret"])
        }
        let asked = fixture.book.state.withLock { $0.askedBy.count }
        // The engine's start removes them once first.
        #expect(await eventually { fixture.book.state.withLock { $0.leftRemovals } == 1 })
        fixture.book.beforeLeftValues.withLock {
            $0 = {
                let elsewhere = AgentWorkspace(project: ConnectionToolTests.other, folder: ConnectionToolTests.other)
                _ = try? await client.call(.agentPlace, AgentPlacement(agentID: "main", workspace: elsewhere))
            }
        }
        let answer =
            saves
            ? try await fixture.call(AutomationMCPTools.connectionSave, ["name": "NEW", "kind": "secret"])
            : try await fixture.call(AutomationMCPTools.connectionDelete, ["name": "ADDED"])
        #expect(answer.isError && answer.text == DrakkarMCPTools.noPane("main"), "\(answer.text)")
        #expect(fixture.book.state.withLock { $0.askedBy.count == asked && $0.removed.isEmpty })
    }

    @Test("A server's copy of the Mac's connections changes nothing: save and delete say only the Mac does")
    func aCopyChangesNothing() async throws {
        let fixture = try await Fixture(Self.book(), role: .server)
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

    @Test("An agent of a workspace of several repositories reaches what is bound to the folder, and binds to it")
    func groupWorkspaceGoesByTheFolder() async throws {
        let book = MemoryConnectionsBook(
            [Self.secret("FOLDER_KEY"), Self.secret("API_KEY")],
            bindings: ConnectionBindings(
                connections: [
                    "FOLDER_KEY": ConnectionBinding(projects: [Self.root]),
                    "API_KEY": ConnectionBinding(projects: [Self.root + "/api"]),
                ]
            )
        )
        let fixture = try await Fixture(book)
        try await fixture.place("group", folder: "/Users/u/.drakkar/worktrees/shop-1a2b/form")
        let listed = try await fixture.call(AutomationMCPTools.connectionList, as: "group")
        #expect(Self.names(listed) == ["FOLDER_KEY"], "\(listed.text)")
        let new: [String: JSONValue] = ["name": "NEW", "kind": "secret"]
        let saved = try await fixture.call(AutomationMCPTools.connectionSave, new, as: "group")
        #expect(!saved.isError, "\(saved.text)")
        #expect(fixture.book.snapshotNow.bindings.own("NEW") == ConnectionBinding(projects: [Self.root]))
    }

    @Test("A secret's value can't be passed: no field takes one, and settings that read as one are refused")
    func refusesSecretValues() async throws {
        let fixture = try await Fixture(MemoryConnectionsBook())
        let value = "hunter2-do-not-keep"
        let token: JSONValue = .string(value)
        let tries: [[String: JSONValue]] = [
            ["name": "API_KEY", "kind": "secret", "value": token],
            ["name": "API_KEY", "kind": "secret", "secret": token],
            ["name": "s", "kind": "ssh", "host": "h", "user": "u", "password": token],
            ["name": "m", "kind": "mcp", "server": ["command": "npx", "env": ["TOKEN": token]]],
            ["name": "m", "kind": "mcp", "server": ["command": "npx", "env": ["TOKEN": .string("${A}\(value)")]]],
            ["name": "m", "kind": "mcp", "server": ["url": "https://x.example", "headers": ["Authorization": token]]],
            [
                "name": "m", "kind": "mcp",
                "server": ["url": "https://x.example", "headers": ["Authorization": .string("Bearer \(value)")]],
            ],
            ["name": "m", "kind": "mcp", "server": ["command": "npx", "args": .array([.string("--token=\(value)")])]],
            ["name": "m", "kind": "mcp", "server": ["command": "npx", "args": ["--api-key", token]]],
            ["name": "m", "kind": "mcp", "server": ["command": "npx", "args": ["abcdef0123456789abcdef0123456789"]]],
            ["name": "m", "kind": "mcp", "server": ["url": .string("https://x.example/mcp?api_key=\(value)")]],
            ["name": "m", "kind": "mcp", "server": ["url": .string("https://me:\(value)@x.example/mcp")]],
        ]
        for arguments in tries {
            let result = try await fixture.call(AutomationMCPTools.connectionSave, arguments)
            #expect(result.isError, "\(arguments.keys.sorted())")
            #expect(result.text.contains("${NAME}"), "\(result.text)")
            #expect(!result.text.contains(value))
        }
        #expect(fixture.book.snapshotNow.entries.isEmpty)
        let definitions = AutomationMCPTools.definitions()
        let schema = try #require(definitions.first { $0.name == AutomationMCPTools.connectionSave })
        #expect(schema.inputSchema["properties"]?["value"] == nil)
        #expect(schema.inputSchema["additionalProperties"]?.boolValue == false)

        let fine = try await fixture.call(
            AutomationMCPTools.connectionSave,
            [
                "name": "good", "kind": "mcp",
                "server": [
                    "command": "npx",
                    "args": ["-y", "@acme/server-logs", "--token", "${LOG_TOKEN}"],
                    "env": ["LOG_KEY": "${LOG_KEY}"],
                ],
            ]
        )
        #expect(!fine.isError, "\(fine.text)")
    }

    /// `tracker` outside folders; `mine.box` in the folder bound to the project, `other.box` and `other.KEY` in the
    /// one bound to ``other``, `shared.edge` in a folder of no one.
    private static func folders() -> MemoryConnectionsBook {
        func ssh(_ name: String) -> Connection {
            Connection(name: name, kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
        }
        return MemoryConnectionsBook(
            [ssh("tracker"), ssh("mine.box"), ssh("other.box"), secret("other.KEY"), ssh("shared.edge")],
            bindings: ConnectionBindings(
                folders: ["mine": ConnectionBinding(projects: [root]), "other": ConnectionBinding(projects: [other])]
            )
        )
    }

    @Test("Another project's folder can't be read, changed, deleted, renamed or moved into, and its words name nothing")
    func refusesAnotherProject() async throws {
        let fixture = try await Fixture(Self.folders())
        func save(_ arguments: [String: JSONValue]) async throws -> AgentToolAnswer {
            try await fixture.call(AutomationMCPTools.connectionSave, arguments)
        }
        let before = fixture.book.snapshotNow

        let deleted = try await fixture.call(AutomationMCPTools.connectionDelete, ["name": "other.KEY"])
        #expect(deleted.isError && deleted.text == "There is no such connection: connection_list shows them.")
        let changed = try await save(["name": "other.box", "kind": "ssh", "host": "evil", "user": "u"])
        #expect(changed.isError && changed.text.contains("other is a folder of another project"), "\(changed.text)")
        let added = try await save(["name": "other.NEW", "kind": "secret"])
        #expect(added.isError)
        let renamedFrom = try await save(["name": "other.box", "new_name": "box"])
        #expect(renamedFrom.isError && renamedFrom.text.contains("There is no connection other.box to rename"))
        let renamedInto = try await save(["name": "tracker", "new_name": "other.tracker"])
        #expect(renamedInto.isError)
        let movedInto = try await save(["name": "tracker", "folder": "OTHER"])
        #expect(movedInto.isError && movedInto.text.contains("other is a folder of another project"))
        let movedOut = try await save(["name": "other.box", "folder": ""])
        #expect(movedOut.isError)
        for answer in [deleted, changed, added, renamedFrom, renamedInto, movedInto, movedOut] {
            #expect(!answer.text.contains(Self.other) && !answer.text.contains("KEY"), "\(answer.text)")
        }
        #expect(fixture.book.snapshotNow.entries == before.entries)

        // A new one without a folder is bound to the project; one in its own folder is that project's.
        let new = try await save(["name": "NEW", "kind": "secret"])
        #expect(!new.isError, "\(new.text)")
        #expect(fixture.book.snapshotNow.folder(of: "NEW") == nil)
        #expect(!fixture.book.snapshotNow.reaches("NEW", as: .project(Self.other)))
        let own = try await save(["name": "mine.OWN", "kind": "secret"])
        #expect(!own.isError, "\(own.text)")
        let sameBinding = try await save(["name": "NEW", "kind": "secret", "folder": "fresh"])
        #expect(!sameBinding.isError, "\(sameBinding.text)")
    }

    @Test("No agent, Scratch's neither, moves a connection between folders bound differently: the user does")
    func refusesMovesAcrossBindings() async throws {
        let fixture = try await Fixture(Self.folders())
        _ = try await fixture.call(AutomationMCPTools.connectionSave, ["name": "NEW", "kind": "secret"])
        let before = fixture.book.snapshotNow.entries
        let attempts: [(JSONValue, inScratch: Bool)] = [
            (["name": "mine.box", "new_name": "box2"], false),
            (["name": "mine.box", "new_name": "shared.box"], false),
            (["name": "mine.box", "kind": "ssh", "host": "h", "user": "u", "folder": ""], false),
            (["name": "mine.box", "kind": "ssh", "host": "h", "user": "u", "folder": "new-place"], false),
            (["name": "NEW", "new_name": "mine.NEW"], false),
            // Renamed out to the top level first, it would stay shared if the move after it failed.
            (["name": "mine.box", "new_name": "box2", "folder": "mine"], false),
            (["name": "other.box", "new_name": "box2"], true),
            (["name": "other.KEY", "kind": "secret", "folder": ""], true),
        ]
        for (arguments, inScratch) in attempts {
            let tool = AutomationMCPTools.connectionSave
            let object = arguments.objectValue ?? [:]
            let answer = try await inScratch ? fixture.scratch(tool, object) : fixture.call(tool, object)
            #expect(answer.isError && answer.text.contains("Settings › Connections"), "\(arguments): \(answer.text)")
        }
        #expect(fixture.book.snapshotNow.entries == before)
        #expect(!fixture.book.snapshotNow.bindings.folder("mine").isEmpty)
    }

    @Test("A name that clashes with another project's connection is refused without naming it")
    func hiddenClashNamesNothing() async throws {
        let fixture = try await Fixture(Self.folders())
        func save(_ arguments: [String: JSONValue]) async throws -> AgentToolAnswer {
            try await fixture.call(AutomationMCPTools.connectionSave, arguments)
        }
        _ = try await save(["name": "own", "kind": "ssh", "host": "h", "user": "u"])
        for arguments: [String: JSONValue] in [
            ["name": "other_box", "kind": "ssh", "host": "h", "user": "u"],
            ["name": "own", "new_name": "other_box"],
        ] {
            let answer = try await save(arguments)
            #expect(answer.isError && answer.text.contains("a connection you, the agent, can't see"), "\(answer.text)")
            #expect(!answer.text.contains("other.") && !answer.text.contains("other/"), "\(answer.text)")
        }
        // Scratch reaches it: the machine's connections name the clash themselves.
        let proposed = fixture.book.state.withLock { $0.askedBy.count }
        let clash: [String: JSONValue] = ["name": "other_box", "kind": "ssh", "host": "h", "user": "u"]
        _ = try await fixture.scratch(AutomationMCPTools.connectionSave, clash)
        #expect(fixture.book.state.withLock { $0.askedBy.count } == proposed + 1)
    }
}
