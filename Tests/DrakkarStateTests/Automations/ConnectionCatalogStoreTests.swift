import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The connections an agent's instructions list", .hangGuard)
struct ConnectionCatalogStoreTests {
    private static let shop = "/Users/dev/Projects/shop"

    /// What the agents of the project at `root` are told of, by the window's copy of the book.
    private static func catalog(of store: ConnectionsStore, ofProjectAt root: String) -> [ConnectionCatalog.Entry] {
        store.snapshot.catalog(for: .project(ConnectionReach.key(root) ?? ""))
    }

    private func ssh(_ name: String) -> Connection {
        Connection(name: name, kind: .ssh(SSHServer(host: "10.0.0.1", user: "deploy", key: .file("~/.ssh/id_ed25519"))))
    }

    @Test("A project's agent: only what is bound to its project; Scratch's: every one; by name and kind")
    func boundOnly() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let tracker = Connection(name: "tracker", kind: .mcpHTTP(MCPHTTPServer(url: "https://tracker.example/mcp")))
        for connection in [ssh("prod"), ssh("landing"), tracker, Connection(name: "TOKEN", kind: .secret)] {
            try await store.save(connection, replacing: nil)
        }
        try await store.bind(connection: "prod", to: ConnectionBinding(projects: [Self.shop]), notifying: false)
        try await store.bind(connection: "tracker", to: ConnectionBinding(projects: [Self.shop]), notifying: false)
        try await store.bind(connection: "TOKEN", to: ConnectionBinding(projects: [Self.shop]), notifying: false)

        #expect(
            Self.catalog(of: store, ofProjectAt: Self.shop) == [
                ConnectionCatalog.Entry(name: "prod", kind: .ssh),
                ConnectionCatalog.Entry(name: "tracker", kind: .mcp),
                ConnectionCatalog.Entry(name: "TOKEN", kind: .secret),
            ]
        )
        #expect(
            Set(store.snapshot.catalog(for: .scratch)) == [
                ConnectionCatalog.Entry(name: "prod", kind: .ssh),
                ConnectionCatalog.Entry(name: "landing", kind: .ssh),
                ConnectionCatalog.Entry(name: "tracker", kind: .mcp),
                ConnectionCatalog.Entry(name: "TOKEN", kind: .secret),
            ]
        )
        #expect(Self.catalog(of: store, ofProjectAt: "/Users/dev/Projects/other").isEmpty)

        store.stop()
    }

    @Test("Scratch's agent starts without a secret Keychain would ask for, and no dialog; a project's agent asks")
    func scratchReadsQuietly() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        for name in ["HELD", "FREE"] {
            try await store.save(try Connection.secret(name: name), replacing: nil)
            try await store.setValue("\(name)-value", for: name, in: name)
        }
        try await store.bind(connection: "HELD", to: ConnectionBinding(projects: [Self.shop]), notifying: false)
        try await store.bind(connection: "FREE", to: ConnectionBinding(projects: [Self.shop]), notifying: false)
        fixture.keychain.needDialog(for: "HELD/HELD")

        #expect(await store.agentEnvironment(for: .scratch) == ["FREE": "FREE-value"])
        #expect(fixture.keychain.dialogs.isEmpty)
        let shop = await store.agentEnvironment(for: .project(Self.shop))
        #expect(shop == ["FREE": "FREE-value", "HELD": "HELD-value"])
        #expect(fixture.keychain.dialogs == ["HELD/HELD"])
        store.stop()
    }

    @Test("An agent of a tab restored before the window read the connections starts with its secrets")
    func restoredBeforeTheFirstRead() async throws {
        let fixture = try AutomationsFixture()
        let config = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        _ = try await config.saveFromForm(try Connection.secret(name: "KEY"), replacing: nil)
        try await config.secrets.set("value", for: "KEY", in: "KEY")
        try await config.addFolder("cloud", moving: "KEY")
        try await config.bind(folder: "cloud", to: ConnectionBinding(projects: [Self.shop]))
        let store = fixture.connections

        #expect(store.entry(named: "cloud.KEY") == nil)
        #expect(await store.agentEnvironment(for: .project(Self.shop)) == ["KEY": "value"])
    }

    @Test("The environment the user marks is saved, shows in the catalog, and an agent's version keeps it")
    func environment() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(ssh("prod"), replacing: nil)
        try await store.bind(connection: "prod", to: ConnectionBinding(projects: [Self.shop]), notifying: false)

        try await store.setEnvironment(.production, of: "prod")

        #expect(store.entry(named: "prod")?.allowed?.environment == .production)
        #expect(Self.catalog(of: store, ofProjectAt: Self.shop).first?.environment == .production)
        var proposed = ssh("prod")
        proposed.kind = .ssh(SSHServer(host: "10.0.0.2", user: "deploy", key: .file("~/.ssh/id_ed25519")))
        let config = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        let author = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: Date())
        _ = try await config.ask(proposed, by: author)
        await store.refresh()
        let asked = store.snapshot.shownRequest(about: "prod")?.proposed
        #expect(asked?.environment == .production && asked?.kind == proposed.kind)

        try await store.save(Connection(name: "TOKEN", kind: .secret), replacing: nil)
        await #expect(throws: AutomationActionError.self) { try await store.setEnvironment(.production, of: "TOKEN") }
        store.stop()
    }
}
