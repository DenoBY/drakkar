import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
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
                book = MacConnectionsBook(services: services, folder: support, removesLeftValues: false)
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
            get throws { try #require(book as? any ConnectionsBookEdits) }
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
        #expect((fixture.book is any ConnectionsBookEdits) == Kind.changing.contains(kind))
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
        let renames = try await fixture.edits.rename("OWN", to: "MINE", freeing: Self.noneTaken)
        #expect(renames == [ConnectionRename(from: "OWN", to: "MINE")])
        let snapshot = try await fixture.snapshot()
        #expect(snapshot.entry(named: "OWN") == nil)
        #expect(snapshot.entry(named: "MINE")?.allowed?.name == "MINE")
        #expect(snapshot.reaches("MINE", as: .agent(.project(Self.root))))
        let mine = Connection(name: "MINE", kind: .secret)
        #expect(await fixture.book.secretsSet(of: [mine]) == ["MINE": ["MINE": true]])
        await #expect(throws: ConnectionsBookError.self) {
            _ = try await fixture.edits.rename("MINE", to: "FREE", freeing: Self.noneTaken)
        }
    }

    @Test("A connection goes into a new folder and out of it again under its folder's name", arguments: Kind.changing)
    func folders(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        let freed = Mutex<[String]>([])
        let freeing: ConnectionNamesFreeing = { names in freed.withLock { $0 += names } }
        let filed = try await fixture.edits.addFolder("ops", moving: "tracker", freeing: freeing)
        #expect(filed == [ConnectionRename(from: "tracker", to: "ops.tracker")])
        #expect(try await fixture.snapshot().folder(of: "ops.tracker") == "ops")
        let tracker = Connection(
            name: "ops.tracker",
            kind: .mcpStdio(MCPStdioServer(command: "tracker", args: [], env: ["TOKEN": "${TOKEN}"]))
        )
        #expect(await fixture.book.secretsSet(of: [tracker]) == ["ops.tracker": ["TOKEN": true]])
        let out = try await fixture.edits.move("ops.tracker", toFolder: nil, freeing: freeing)
        #expect(out == [ConnectionRename(from: "ops.tracker", to: "tracker")])
        #expect(freed.withLock { $0 } == ["ops.tracker", "tracker"])
        #expect(try await fixture.snapshot().entry(named: "tracker") != nil)
    }

    @Test("A binding gives the connection to the project's agents", arguments: Kind.changing)
    func bind(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        try await fixture.edits.bind(connection: "FREE", to: Self.binding)
        #expect(try await fixture.snapshot().reaches("FREE", as: .agent(.project(Self.root))))
    }

    @Test("A name not freed is not taken", arguments: Kind.changing)
    func notFreed(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        let refusal = ConnectionsBookError("The values of the deleted MINE are still in Keychain: Keychain is locked.")
        let error = await #expect(throws: ConnectionsBookError.self) {
            _ = try await fixture.edits.rename("OWN", to: "MINE") { _ throws(ConnectionsBookError) in throw refusal }
        }
        #expect(error == refusal)
        #expect(try await fixture.snapshot().entry(named: "OWN") != nil)
    }

    @Test(
        "A deleted connection keeps its values until they are erased, and comes back as it stood",
        arguments: Kind.changing
    )
    func removeAndRestore(_ kind: Kind) async throws {
        let fixture = try await Fixture(kind)
        let removed = try await fixture.edits.remove("OWN")
        #expect(removed.entry.name == "OWN")
        #expect(ConnectionReach.agent(.project(Self.root)).reaches(removed.binding))
        #expect(try await fixture.snapshot().entry(named: "OWN") == nil)
        await #expect(throws: ConnectionsBookError.self) { _ = try await fixture.edits.remove("OWN") }
        let own = Connection(name: "OWN", kind: .secret)
        #expect(await fixture.book.secretsSet(of: [own]) == ["OWN": ["OWN": true]])

        try await fixture.edits.restore(removed)
        let back = try await fixture.snapshot()
        #expect(back.entry(named: "OWN")?.allowed == own)
        #expect(back.reaches("OWN", as: .agent(.project(Self.root))))
        await #expect(throws: ConnectionsBookError.self) { try await fixture.edits.restore(removed) }

        _ = try await fixture.edits.remove("OWN")
        try await fixture.edits.eraseValues(of: "OWN", revoking: TaskBag())
        #expect(await fixture.book.secretsSet(of: [own]) == ["OWN": ["OWN": false]])
    }

    // MARK: - The Mac's

    private static let noneTaken: ConnectionNamesFreeing = { _ in }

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
        _ = try await fixture.edits.rename("tracker", to: "tickets", freeing: Self.noneTaken)
        var renamed = proposed
        renamed.name = "tickets"
        #expect(AgentChangeLog(folder: folder).authors(ofConnections: [renamed]) == ["tickets": author])
    }

    @Test("The Mac moves a renamed connection's values in Keychain and keeps a deleted one's for its Undo")
    func macKeychain() async throws {
        let fixture = try await Fixture(.mac)
        let keychain = try #require(fixture.keychain)
        _ = try await fixture.edits.rename("tracker", to: "tickets", freeing: Self.noneTaken)
        let moved = keychain.items
        #expect(moved.values.contains(Self.token))
        #expect(moved.keys.contains { $0.contains("tickets") })
        #expect(!moved.keys.contains { $0.contains("tracker") })
        _ = try await fixture.edits.remove("OWN")
        #expect(keychain.items.values.contains(Self.value))
    }

    @Test("The Mac erases the values no connection names once a launch, and only where it is asked to")
    func macLeftValues() async throws {
        let fixture = try await Fixture(.mac)
        let keychain = try #require(fixture.keychain)
        _ = try await fixture.edits.remove("OWN")
        await (try fixture.edits).removeLeftValues()
        #expect(keychain.items.values.contains(Self.value))

        let folder = try #require(fixture.folder)
        let services = ConnectionServices(
            folder: AppSupportFolder(url: folder.url),
            keychain: keychain,
            client: MCPClient(),
            processes: TestProcesses()
        )
        let book = MacConnectionsBook(
            services: services,
            folder: AppSupportFolder(url: folder.url),
            removesLeftValues: true
        )
        await book.removeLeftValues()
        #expect(!keychain.items.values.contains(Self.value))
        #expect(keychain.items.values.contains(Self.token))
        try await services.config.secrets.set(Self.value, for: "LEFT", in: "LEFT")
        await book.removeLeftValues()
        #expect(keychain.items.values.contains(Self.value))
    }
}
