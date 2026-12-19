import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// What the engine reads and changes of a machine's connections, the same over every book: the user's Mac's files and
/// Keychain, a server's copy, and the book of the engine's tests.
@Suite(.hangGuard)
struct ConnectionsBookContractTests {
    private static let root = "/Users/u/shop"
    private static let other = "/Users/u/zebra"
    private static let value = "sk_live_contract_1"
    private static let token = "tok_contract_2"

    /// `OWN`, bound to ``root`` and set; `FREE`, bound to nobody and not set; `tracker`, an MCP server whose `TOKEN`
    /// is set.
    private static let connections = [
        Connection(name: "OWN", kind: .secret),
        Connection(name: "FREE", kind: .secret),
        Connection(
            name: "tracker",
            kind: .mcpStdio(MCPStdioServer(command: "tracker", args: [], env: ["TOKEN": "${TOKEN}"]))
        ),
    ]
    private static let values: [SecretKey: String] = [
        SecretKey(connection: "OWN", name: "OWN"): value,
        SecretKey(connection: "tracker", name: "TOKEN"): token,
    ]
    private static let binding = ConnectionBinding(projects: [root])

    enum Kind: CaseIterable, CustomTestStringConvertible {
        case mac, server, memory

        var testDescription: String {
            switch self {
            case .mac: "the Mac's"
            case .server: "a server's copy"
            case .memory: "the tests' own"
            }
        }

        /// The books that change their connections.
        static let changing: [Kind] = [.mac, .memory]
    }

    /// A book of ``connections`` with ``values``, `OWN` bound to ``root``, and what it keeps alive.
    private struct Fixture {
        let book: any ConnectionsBook
        let folder: TempFolder?
        let keychain: FakeKeychain?

        init(_ kind: Kind) async throws {
            switch kind {
            case .mac:
                let temp = try TempFolder()
                let keychain = FakeKeychain()
                let support = AppSupportFolder(url: temp.url)
                let services = ConnectionServices(
                    folder: support,
                    keychain: keychain,
                    client: MCPClient(),
                    processes: TestProcesses()
                )
                for connection in ConnectionsBookContractTests.connections {
                    _ = try await services.config.saveFromForm(connection, replacing: nil)
                }
                try await services.config.bind(connection: "OWN", to: ConnectionsBookContractTests.binding)
                for (key, value) in ConnectionsBookContractTests.values {
                    try await services.config.secrets.set(value, for: key.name, in: key.connection)
                }
                book = MacConnectionsBook(services: services, folder: support)
                folder = temp
                self.keychain = keychain
            case .server:
                let store = ConnectionStore(folder: nil, log: .silent)
                for connection in ConnectionsBookContractTests.connections {
                    let binding = connection.name == "OWN" ? ConnectionsBookContractTests.binding : .none
                    try await store.put(try connection.synced(binding: binding))
                }
                for (key, value) in ConnectionsBookContractTests.values {
                    try await store.putSecret(key, value: value, stamp: "1")
                }
                book = ServerConnectionsBook(
                    store: store,
                    machineFolder: nil,
                    processes: TestProcesses(),
                    log: .silent
                )
                folder = nil
                keychain = nil
            case .memory:
                book = MemoryConnectionsBook(
                    ConnectionsBookContractTests.connections,
                    bindings: ConnectionBindings(connections: ["OWN": ConnectionsBookContractTests.binding]),
                    values: Set(ConnectionsBookContractTests.values.keys)
                )
                folder = nil
                keychain = nil
            }
        }

        var edits: any ConnectionsBookEdits {
            get throws { try #require(book.edits) }
        }

        func snapshot() async throws -> ConnectionsSnapshot {
            try await book.snapshot()
        }
    }

    // MARK: - Reading

    @Test("What runs is what the book lists, with its binding", arguments: Kind.allCases)
    func snapshot(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        let snapshot = try await fixture.snapshot()
        #expect(snapshot.entries.map(\.name).sorted() == ["FREE", "OWN", "tracker"])
        #expect(snapshot.entries.allSatisfy { $0.change == nil && $0.allowed != nil })
        #expect(snapshot.reaches("OWN", as: .agent(.project(Self.root))))
        #expect(!snapshot.reaches("OWN", as: .agent(.project(Self.other))))
        #expect(!snapshot.reaches("FREE", as: .agent(.project(Self.root))))
    }

    @Test("Of a secret it tells only whether it is set", arguments: Kind.allCases)
    func secretsSet(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        let set = await fixture.book.secretsSet(of: Self.connections)
        #expect(set == ["OWN": ["OWN": true], "FREE": ["FREE": false], "tracker": ["TOKEN": true]])
        let told = "\(set)"
        #expect(!told.contains(Self.value) && !told.contains(Self.token))
    }

    @Test("An agent starts with the plain secrets bound to its project alone", arguments: [Kind.mac, .server])
    func environment(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        #expect(await fixture.book.environment(for: .project(Self.root)) == ["OWN": Self.value])
        #expect(await fixture.book.environment(for: .project(Self.other)) == [:])
    }

    @Test("Only the user's Mac changes its connections", arguments: Kind.allCases)
    func changes(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        #expect((fixture.book.edits != nil) == Kind.changing.contains(kind))
    }

    // MARK: - Changing

    @Test("A proposal waits for Allow and a new one of a name there is refused", arguments: Kind.changing)
    func propose(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        let author = AgentChangeAuthor(agent: .claude, place: "shop", savedAt: Date(timeIntervalSince1970: 1_000))
        let proposed = Connection(name: "NEW", kind: .secret)
        let entry = try await fixture.edits.propose(proposed, by: author, asNew: true)
        #expect(entry?.current == proposed)
        #expect(entry?.allowed == nil)
        #expect(entry?.change != nil)
        await #expect(throws: ConnectionsBookError.self) {
            _ = try await fixture.edits.propose(proposed, by: author, asNew: true)
        }
    }

    @Test("A rename takes the values, the Allow and the binding along", arguments: Kind.changing)
    func rename(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        let renames = try await fixture.edits.rename("OWN", to: "MINE")
        #expect(renames == [ConnectionRename(from: "OWN", to: "MINE")])
        let snapshot = try await fixture.snapshot()
        #expect(snapshot.entry(named: "OWN") == nil)
        #expect(snapshot.entry(named: "MINE")?.allowed?.name == "MINE")
        #expect(snapshot.reaches("MINE", as: .agent(.project(Self.root))))
        let mine = Connection(name: "MINE", kind: .secret)
        #expect(await fixture.book.secretsSet(of: [mine]) == ["MINE": ["MINE": true]])
        await #expect(throws: ConnectionsBookError.self) {
            _ = try await fixture.edits.rename("MINE", to: "FREE")
        }
    }

    @Test("A connection goes into a new folder and out of it again under its folder's name", arguments: Kind.changing)
    func folders(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        let filed = try await fixture.edits.addFolder("ops", moving: "tracker")
        #expect(filed == [ConnectionRename(from: "tracker", to: "ops.tracker")])
        #expect(try await fixture.snapshot().folder(of: "ops.tracker") == "ops")
        let tracker = Connection(
            name: "ops.tracker",
            kind: .mcpStdio(MCPStdioServer(command: "tracker", args: [], env: ["TOKEN": "${TOKEN}"]))
        )
        #expect(await fixture.book.secretsSet(of: [tracker]) == ["ops.tracker": ["TOKEN": true]])
        let out = try await fixture.edits.move("ops.tracker", toFolder: nil)
        #expect(out == [ConnectionRename(from: "ops.tracker", to: "tracker")])
        #expect(try await fixture.snapshot().entry(named: "tracker") != nil)
    }

    @Test("A binding gives the connection to the project's agents", arguments: Kind.changing)
    func bind(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        try await fixture.edits.bind(connection: "FREE", to: Self.binding)
        #expect(try await fixture.snapshot().reaches("FREE", as: .agent(.project(Self.root))))
    }

    @Test("A deleted connection is gone, and one not there is refused", arguments: Kind.changing)
    func remove(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        try await fixture.edits.remove("FREE")
        #expect(try await fixture.snapshot().entry(named: "FREE") == nil)
        await #expect(throws: ConnectionsBookError.self) { try await fixture.edits.remove("FREE") }
    }

    // MARK: - The Mac's

    @Test("The Mac notes which agent proposed a change, by the connection's name after a rename")
    func macNotesTheAuthor() async throws {
        let fixture = try await Fixture(.mac)
        let folder = AppSupportFolder(url: try #require(fixture.folder).url)
        let author = AgentChangeAuthor(agent: .claude, place: "shop", savedAt: Date(timeIntervalSince1970: 1_000))
        let proposed = Connection(
            name: "tracker",
            kind: .mcpStdio(MCPStdioServer(command: "tracker-2", args: [], env: ["TOKEN": "${TOKEN}"]))
        )
        _ = try await fixture.edits.propose(proposed, by: author, asNew: false)
        _ = try await fixture.edits.rename("tracker", to: "tickets")
        var renamed = proposed
        renamed.name = "tickets"
        #expect(AgentChangeLog(folder: folder).authors(ofConnections: [renamed]) == ["tickets": author])
    }

    @Test("The Mac moves a renamed connection's values in Keychain and keeps a deleted one's for its Undo")
    func macKeychain() async throws {
        let fixture = try await Fixture(.mac)
        let keychain = try #require(fixture.keychain)
        _ = try await fixture.edits.rename("tracker", to: "tickets")
        let moved = keychain.items
        #expect(moved.values.contains(Self.token))
        #expect(moved.keys.contains { $0.contains("tickets") })
        #expect(!moved.keys.contains { $0.contains("tracker") })
        try await fixture.edits.remove("OWN")
        #expect(keychain.items.values.contains(Self.value))
    }
}
