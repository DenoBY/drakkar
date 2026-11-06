import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The folders the page files connections in", .hangGuard)
struct ConnectionsStoreFolderTests {
    private static let tracker = Connection(
        name: "tracker",
        kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:1/mcp"))
    )

    @Test("Folders are made, filled, renamed and deleted through the store, which shows each change at once")
    func changes() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)

        try await store.addFolder("Prod", moving: "tracker")
        #expect(store.snapshot.folder(of: "tracker") == "Prod")
        try await store.addFolder("Empty")
        await #expect(throws: AutomationActionError.self) { try await store.addFolder("empty") }

        try await store.move("tracker", to: "Empty")
        #expect(store.snapshot.folder(of: "tracker") == "Empty")
        try await store.renameFolder("Empty", to: "Stage")
        #expect(store.snapshot.folder(of: "tracker") == "Stage")
        try await store.rename("tracker", to: "issues")
        #expect(store.snapshot.folder(of: "issues") == "Stage")

        try await store.deleteFolder("Stage")
        #expect(store.snapshot.folders.map(\.name) == ["Prod"])
        #expect(store.entry(named: "issues") != nil && store.snapshot.folder(of: "issues") == nil)
        store.stop()
    }

    @Test("Undo of a delete puts the connection back in its folder, where it stood there")
    func undoKeepsPlace() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let logs = Connection(name: "logs", kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:1/logs")))
        try await store.save(Self.tracker, replacing: nil)
        try await store.save(logs, replacing: nil)
        try await store.addFolder("Prod", moving: "tracker")
        try await store.move("logs", to: "Prod")

        try await store.delete("tracker")
        #expect(store.snapshot.folders == [ConnectionFolder(name: "Prod", connections: ["logs"])])
        try await store.undoDelete("tracker")
        #expect(store.snapshot.folders == [ConnectionFolder(name: "Prod", connections: ["tracker", "logs"])])
        store.stop()
    }

    @Test("Remove from Folder puts the row right under its folder; a drag's move reaches the list at once")
    func outOfFolder() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let logs = Connection(name: "logs", kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:1/logs")))
        try await store.save(Self.tracker, replacing: nil)
        try await store.save(logs, replacing: nil)
        try await store.addFolder("Prod", moving: "tracker")
        try await store.move(.folder("Prod"), to: ConnectionListPlace(before: .connection("logs")))
        #expect(store.snapshot.order == [.folder("Prod"), .connection("logs")])

        try await store.move("tracker", to: nil)
        #expect(store.snapshot.order == [.folder("Prod"), .connection("tracker"), .connection("logs")])
        store.stop()
    }
}
