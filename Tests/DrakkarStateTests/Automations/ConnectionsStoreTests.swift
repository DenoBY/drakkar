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

    @Test("The app's start removes what a quit during a delete's Undo left in Keychain, on the user's own folder only")
    func leftValuesAtStart() async throws {
        let fixture = try AutomationsFixture(ownsJob: true)
        let config = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        _ = try await config.saveFromForm(Self.tracker, replacing: nil)
        try await fixture.keychain.store("kept", for: "tracker/KEY")
        try await fixture.keychain.store("left", for: "deleted/KEY")

        await fixture.connections.start()
        await fixture.connections.leftValues?.value

        #expect(try await fixture.keychain.accounts() == ["tracker/KEY"])
        fixture.connections.stop()

        // Harnesses and tests share the service with the user's connections, and their files name none of them.
        let other = try AutomationsFixture()
        try await other.keychain.store("the user's", for: "deleted/KEY")
        _ = try await ConnectionsConfig(folder: other.support, keychain: other.keychain)
            .saveFromForm(Self.tracker, replacing: nil)
        await other.connections.start()
        #expect(other.connections.leftValues == nil)
        #expect(try await other.keychain.accounts() == ["deleted/KEY"])
        other.connections.stop()
    }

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

    /// The automations of ``usedTracker(_:)``.
    private struct TrackerUsers {
        var byTool: UUID
        var bySecret: UUID
        var other: UUID
    }

    /// Two automations that use tracker, by a tool and by its secret, and one that doesn't.
    private func usedTracker(_ fixture: AutomationsFixture) async throws -> TrackerUsers {
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        let byTool = try #require(try await fixture.create("By tool", tools: ["tracker.create"]).automation)
        let bySecret = try await fixture.automations.create(
            Automation(id: UUID(), name: "By secret", secretFrom: "tracker"),
            prompt: "Send it."
        )
        let other = try #require(try await fixture.create("Other", tools: ["drakkar.start_task", "bash"]).automation)
        return TrackerUsers(byTool: byTool.id, bySecret: try #require(bySecret.automation?.id), other: other.id)
    }

    private func stopReason(_ id: UUID, _ fixture: AutomationsFixture) throws -> String? {
        fixture.automations.stopReason(of: try #require(fixture.automations.entry(id: id)))
    }

    @Test("Deleting a connection in use stops its automations with the reason and one failure each in the Inbox")
    func deleteInUse() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let used = try await usedTracker(fixture)
        await fixture.inbox.reload()
        #expect(try stopReason(used.byTool, fixture) == nil)

        let stopped = try await fixture.connections.delete("tracker")

        #expect(Set(stopped) == ["By tool", "By secret"])
        #expect(try stopReason(used.byTool, fixture) == "connection tracker deleted")
        #expect(try stopReason(used.bySecret, fixture) == "connection tracker deleted")
        #expect(try stopReason(used.other, fixture) == nil)
        let items = fixture.inbox.items
        #expect(items.count == 2)
        #expect(Set(items.map(\.automationID)) == [used.byTool, used.bySecret])
        for item in items {
            #expect(item.title == "Can’t run: connection tracker deleted")
            #expect(item.runID == nil)
            #expect(item.sessionID == nil)
            #expect(!item.isSeen)
            #expect(fixture.folder.item(item.id)?.title == item.title)
        }
        guard case .failure(let reason, let lost) = items.first(where: { $0.automationID == used.byTool })?.kind else {
            Issue.record("The record of the automation with a tool is no failure")
            return
        }
        #expect(reason == "Connection tracker was deleted, so its tools are no longer available.")
        #expect(lost == "tracker.create  not available")
        guard case .failure(let secretReason, _) = items.first(where: { $0.automationID == used.bySecret })?.kind else {
            Issue.record("The record of the automation with a secret is no failure")
            return
        }
        #expect(secretReason == "Connection tracker was deleted, so its secret is no longer available.")
        fixture.connections.stop()
    }

    @Test("Undo brings the connection back and takes the failures out of the Inbox and its folder")
    func undoInUse() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let used = try await usedTracker(fixture)
        await fixture.inbox.reload()
        try await fixture.connections.delete("tracker")
        let records = fixture.inbox.items.map(\.id)
        #expect(records.count == 2)

        try await fixture.connections.undoDelete("tracker")
        await fixture.inbox.writesEnded()

        #expect(fixture.connections.entry(named: "tracker")?.allowed == Self.tracker)
        #expect(try stopReason(used.byTool, fixture) == nil)
        #expect(try stopReason(used.bySecret, fixture) == nil)
        #expect(fixture.inbox.items.isEmpty)
        #expect(records.allSatisfy { fixture.folder.item($0) == nil })
        await fixture.inbox.reload()
        #expect(fixture.inbox.items.isEmpty)
        fixture.connections.stop()
    }

    @Test("An automation stands only while it uses what is missing; deleting a connection nobody uses leaves no record")
    func standsWhileMissing() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let used = try await usedTracker(fixture)
        await fixture.inbox.reload()
        try await fixture.connections.delete("tracker")
        #expect(try stopReason(used.byTool, fixture) != nil)

        try await fixture.connections.save(Self.changed, replacing: nil)
        #expect(try stopReason(used.byTool, fixture) == nil)
        let afterAdding = fixture.inbox.items.count

        let unused = Connection(name: "unused", kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:3/mcp")))
        try await fixture.connections.save(unused, replacing: nil)
        let stopped = try await fixture.connections.delete("unused")
        #expect(stopped.isEmpty)
        #expect(fixture.inbox.items.count == afterAdding)
        fixture.connections.stop()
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
