import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The connections the page changes", .timeLimit(.minutes(2)))
struct ConnectionsStoreTests {
    private static let tracker = Connection(
        name: "tracker",
        kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:1/mcp"))
    )
    private static let changed = Connection(
        name: "tracker",
        kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:2/mcp"))
    )

    @Test("Undo of a delete keeps a change that waited for Allow waiting")
    func undoKeepsWaiting() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        let outside = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        try await outside.propose(Self.changed)
        await store.refresh()
        #expect(store.entry(named: "tracker")?.change == .changed)

        try await store.delete("tracker")
        try await store.undoDelete("tracker")

        let entry = try #require(store.entry(named: "tracker"))
        #expect(entry.change == .changed)
        #expect(entry.allowed == Self.tracker)
        #expect(entry.current == Self.changed)
        store.stop()
    }

    @Test("A new connection under a deleted one's name keeps its values when the Undo window ends")
    func nameUsedAgain() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        try await store.delete("tracker")
        #expect(store.canUndoDelete("tracker"))

        try await store.save(Self.changed, replacing: nil)

        #expect(store.canUndoDelete("tracker") == false)
        store.stop()
    }

    @Test("A rename takes the automations' tools and secret along")
    func renameFollowed() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        var automation = try #require(try await fixture.create(tools: ["tracker.create", "other.read"]).automation)
        automation.secretFrom = "tracker"
        let slug = try #require(fixture.automations.entries.first?.slug)
        try await fixture.automations.edit(
            slug,
            shown: fixture.automations.entries.first?.hash,
            edits: [.settings(automation)]
        )

        try await store.rename("tracker", to: "issues")

        let renamed = try #require(fixture.automations.entries.first?.automation)
        #expect(renamed.tools == ["issues.create", "other.read"])
        #expect(renamed.secretFrom == "issues")
        #expect(fixture.automations.entries.first?.allowRequest == nil)
        store.stop()
    }
}
