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

    private func ssh(_ name: String) -> Connection {
        Connection(name: name, kind: .ssh(SSHServer(host: "10.0.0.1", user: "deploy", key: .file("~/.ssh/id_ed25519"))))
    }

    @Test("Only what is bound to the agent's project, or to Scratch for Scratch's, by name and kind")
    func boundOnly() async throws {
        let fixture = try AutomationsFixture()
        let store = fixture.connections
        let tracker = Connection(name: "tracker", kind: .mcpHTTP(MCPHTTPServer(url: "https://tracker.example/mcp")))
        for connection in [ssh("prod"), ssh("landing"), tracker, Connection(name: "TOKEN", kind: .secret)] {
            try await store.save(connection, replacing: nil)
        }
        try await store.bind(connection: "prod", to: ConnectionBinding(projects: [Self.shop]), notifying: false)
        try await store.bind(connection: "tracker", to: ConnectionBinding(projects: [Self.shop]), notifying: false)
        try await store.bind(connection: "TOKEN", to: ConnectionBinding(projects: [Self.shop]), notifying: false)
        try await store.bind(connection: "landing", to: ConnectionBinding(scratch: true), notifying: false)

        #expect(
            store.catalog(ofProjectAt: Self.shop) == [
                ConnectionCatalog.Entry(name: "prod", kind: .ssh),
                ConnectionCatalog.Entry(name: "tracker", kind: .mcp),
                ConnectionCatalog.Entry(name: "TOKEN", kind: .secret),
            ]
        )
        #expect(store.catalog(for: .scratch) == [ConnectionCatalog.Entry(name: "landing", kind: .ssh)])
        #expect(store.catalog(ofProjectAt: "/Users/dev/Projects/other").isEmpty)

        let scratch = DrakkarTools.scratchInstructions(projects: "", connections: store.catalog(for: .scratch))
        #expect(scratch.contains("Connections of Scratch."))
        #expect(scratch.hasSuffix("\n- landing (SSH)"))
        #expect(!scratch.contains("10.0.0.1"))
        store.stop()
    }
}
