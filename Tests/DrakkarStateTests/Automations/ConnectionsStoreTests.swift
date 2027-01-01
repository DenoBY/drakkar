import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The connections the page changes", .hangGuard)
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
        try await outside.editFile(Self.changed)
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

    @Test("A connection of a kind this Drakkar doesn't know is left out; a save writes the file without it")
    func unknownKind() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        let file = fixture.support.file(ConnectionsConfig.fileName)
        var json = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file)).objectValue)
        let pigeon: JSONValue = ["name": "pigeon-post", "kind": "carrier-pigeon", "loft": "roof"]
        json["connections"] = .array((json["connections"]?.arrayValue ?? []) + [pigeon])
        try JSONEncoder().encode(JSONValue.object(json)).write(to: file)
        await store.refresh()

        #expect(store.entry(named: "pigeon-post") == nil)

        try await store.save(Self.changed, replacing: Self.tracker)
        let written = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        #expect(written["connections"]?.arrayValue?.contains(pigeon) == false, "\(written)")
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
            Automation(id: UUID(), name: "By secret", tools: ["secret(tracker)"]),
            prompt: "Send it."
        )
        let other = try #require(try await fixture.create("Other", tools: ["drakkar.start_task", "bash"]).automation)
        return TrackerUsers(byTool: byTool.id, bySecret: try #require(bySecret.automation?.id), other: other.id)
    }

    private func stopReason(_ id: UUID, _ fixture: AutomationsFixture) throws -> String? {
        fixture.automations.stopReason(of: try #require(fixture.automations.entry(id: id)))
    }

    @Test("Deleting a connection in use stops its automations with the reason and adds nothing to the Inbox")
    func deleteInUse() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let used = try await usedTracker(fixture)
        await fixture.inbox.reload()
        #expect(try stopReason(used.byTool, fixture) == nil)

        let stopped = try await fixture.connections.delete("tracker")

        #expect(Set(stopped) == ["By tool", "By secret"])
        for id in [used.byTool, used.bySecret, used.other] {
            let entry = try #require(fixture.automations.entry(id: id))
            #expect(fixture.automations.missingConnections(of: entry) == (id == used.other ? [] : ["tracker"]))
        }
        #expect(try stopReason(used.byTool, fixture) == "connection tracker deleted")
        #expect(try stopReason(used.bySecret, fixture) == "connection tracker deleted")
        #expect(try stopReason(used.other, fixture) == nil)
        #expect(fixture.inbox.items.isEmpty)
        await fixture.inbox.reload()
        #expect(fixture.inbox.items.isEmpty)
        fixture.connections.stop()
    }

    @Test("Undo brings the connection back and lets its automations go on")
    func undoInUse() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let used = try await usedTracker(fixture)
        try await fixture.connections.delete("tracker")

        try await fixture.connections.undoDelete("tracker")

        #expect(fixture.connections.entry(named: "tracker")?.allowed == Self.tracker)
        #expect(try stopReason(used.byTool, fixture) == nil)
        #expect(try stopReason(used.bySecret, fixture) == nil)
        let entry = try #require(fixture.automations.entry(id: used.bySecret))
        #expect(fixture.automations.missingConnections(of: entry).isEmpty)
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

    @Test("A new connection under a deleted one's name gets none of its values and keeps its own")
    func nameUsedAgain() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        try await store.setValue("deleted one's", for: "OLD", in: "tracker")
        try await store.delete("tracker")
        #expect(store.canUndoDelete("tracker"))

        let typed = ConnectionsStore.Addition(Self.changed, values: ["KEY": "typed"])
        #expect(try await store.add([typed], while: { true }))

        #expect(await eventually { !store.canUndoDelete("tracker") })
        #expect(try await fixture.keychain.accounts() == ["tracker/KEY"])
        store.stop()
    }

    @Test("A refused Undo ends with the deleted connection's values gone, so no new one of its name gets them")
    func undoRefused() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        try await store.setValue("deleted one's", for: "TOKEN", in: "tracker")
        try await store.delete("tracker")
        // An agent writes a connection of the name into the file itself, past the store.
        try await ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain).editFile(Self.changed)

        await #expect(throws: AutomationActionError.self) { try await store.undoDelete("tracker") }

        #expect(store.canUndoDelete("tracker") == false)
        #expect(try await fixture.keychain.accounts().isEmpty)
        store.stop()
    }

    @Test("Add given up while Keychain answered keeps no value and adds nothing")
    func addGivenUp() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let other = Connection(name: "other", kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:3/mcp")))
        var asked = 0

        let added = try await store.add(
            [ConnectionsStore.Addition(Self.tracker, values: ["KEY": "typed"]), ConnectionsStore.Addition(other)],
            while: {
                asked += 1
                return asked == 1
            }
        )

        #expect(added == false)
        #expect(try await fixture.keychain.accounts().isEmpty)
        #expect(store.entry(named: "tracker") == nil)
        #expect(store.entry(named: "other") == nil)
        store.stop()
    }

    @Test("Add under a name in use writes no value")
    func addTaken() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        try await store.setValue("kept", for: "KEY", in: "tracker")

        let typed = ConnectionsStore.Addition(Self.changed, values: ["KEY": "typed"])
        await #expect(throws: AutomationActionError.self) { _ = try await store.add([typed], while: { true }) }

        #expect(try await fixture.keychain.value(of: "tracker/KEY") == "kept")
        store.stop()
    }

    @Test("Change key given up while Keychain answered keeps the key and settings there were")
    func changeKeyGivenUp() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let box = Connection(name: "box", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
        #expect(try await store.add([.ssh(box, key: "old key", passphrase: "")], while: { true }))
        let filed = Connection(name: "box", kind: .ssh(SSHServer(host: "h", user: "u", key: .file("~/.ssh/id"))))
        var asked = 0

        let changed = try await store.changeKey(
            "new key",
            passphrase: "new passphrase",
            of: filed,
            replacing: box,
            while: {
                asked += 1
                return asked == 1
            }
        )

        #expect(changed == false)
        #expect(try await fixture.keychain.value(of: "box/SSH_PRIVATE_KEY") == "old key")
        #expect(try await fixture.keychain.contains("box/SSH_KEY_PASSPHRASE") == false)
        #expect(store.entry(named: "box")?.current == box)

        #expect(try await store.changeKey("new key", passphrase: "", of: box, replacing: box, while: { true }))
        #expect(try await fixture.keychain.value(of: "box/SSH_PRIVATE_KEY") == "new key")
        store.stop()
    }

    @Test("A rename takes the automations' tools and secret along")
    func renameFollowed() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        var automation = try #require(try await fixture.create(tools: ["tracker.create", "other.read"]).automation)
        automation.tools.append("secret(tracker)")
        let slug = try #require(fixture.automations.entries.first?.slug)
        try await fixture.automations.edit(
            slug,
            shown: fixture.automations.entries.first?.hash,
            edits: [.settings(automation)]
        )

        try await store.rename("tracker", to: "issues")

        let renamed = try #require(fixture.automations.entries.first?.automation)
        #expect(renamed.tools == ["issues.create", "other.read", "secret(issues)"])
        #expect(fixture.automations.entries.first?.allowRequest == nil)
        store.stop()
    }

    private func agentCalls(_ tool: String, _ arguments: [String: JSONValue], of fixture: AutomationsFixture)
        async throws
    {
        let root = fixture.harness.root.path(percentEncoded: false)
        let agent = try await otherClient(of: fixture)
        let place = AgentWorkspace(project: root, folder: root)
        _ = try await agent.call(.agentPlace, AgentPlacement(agentID: "main", workspace: place))
        let context = ToolContext.pane(.connection(ConnectionToolFacts(users: [], place: "shop · main")))
        let answer = try await agent.agentTool(
            AgentToolParams(agentID: "main", tool: tool, arguments: arguments, context: context)
        )
        #expect(!answer.isError, "\(answer.text)")
        await agent.disconnect()
    }

    private func requests(_ fixture: AutomationsFixture) -> [AgentRequestNotice] {
        let center = fixture.app.noticeCenter
        let all =
            center.history + center.stack(in: .settings)
            + fixture.app.appWindows.windows.flatMap { center.stack(in: .project($0.id)) }
        return all.compactMap { if case .agentRequest(let notice) = $0.content { notice } else { nil } }
    }

    @Test("An agent's change is told once and answered on the notice; a later one answers for the one before no more")
    func agentChangeTold() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let root = fixture.harness.root.path(percentEncoded: false)
        try await store.save(Self.tracker, replacing: nil)
        try await store.bind(connection: "tracker", to: ConnectionBinding(projects: [root]), notifying: false)
        func save(_ url: String) async throws {
            let change: [String: JSONValue] = ["name": "tracker", "kind": "mcp", "server": ["url": .string(url)]]
            try await agentCalls(AutomationMCPTools.connectionSave, change, of: fixture)
        }

        try await save("http://127.0.0.1:2/mcp")
        #expect(await eventually { requests(fixture).count == 1 })
        let first = try #require(requests(fixture).first)
        #expect(first.title == "Claude wants to change a connection · tracker" && !first.isWhole)
        #expect(store.entry(named: "tracker")?.allowed == Self.tracker)

        try await save("http://127.0.0.1:3/mcp")
        #expect(await eventually { requests(fixture).first?.id != first.id })
        #expect(!fixture.app.waits(first))
        await #expect(throws: AgentRequestGone.self) { try await store.allow(first.id, about: "tracker") }
        let second = try #require(requests(fixture).first)
        try await store.rename("tracker", to: "issues")
        #expect(fixture.app.waits(second) && store.connection(ofRequest: second.id) == "issues")
        await fixture.app.allow(second)
        let server = MCPHTTPServer(url: "http://127.0.0.1:3/mcp")
        #expect(store.entry(named: "issues")?.allowed == Connection(name: "issues", kind: .mcpHTTP(server)))
        #expect(!store.snapshot.waits("issues") && !fixture.app.waits(second))
        store.stop()
    }

    @Test("The user's own changes and edits of the file tell no request")
    func ownChangesTellNoRequest() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        try await ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain).editFile(Self.changed)
        await store.refresh()
        #expect(store.entry(named: "tracker")?.change == .changed)
        #expect(requests(fixture).isEmpty && store.snapshot.requests.isEmpty)
        store.stop()
    }

    @Test("An agent's delete waits; the user's Allow offers its Undo, which puts the connection back with its values")
    func agentDeleteAllowed() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let root = fixture.harness.root.path(percentEncoded: false)
        try await store.save(Self.tracker, replacing: nil)
        try await store.bind(connection: "tracker", to: ConnectionBinding(projects: [root]), notifying: false)
        try await store.setValue("kept", for: "KEY", in: "tracker")
        try await agentCalls(AutomationMCPTools.connectionDelete, ["name": "tracker"], of: fixture)

        #expect(await eventually { requests(fixture).count == 1 })
        #expect(deletions(fixture).isEmpty && store.entry(named: "tracker")?.allowed == Self.tracker)
        _ = try await fixture.create(tools: ["tracker.create"])
        let shown = try #require(store.snapshot.shownRequest(about: "tracker"))
        await #expect(throws: AutomationActionError.self) { try await store.allow(shown) }
        let user = try #require(fixture.automations.entries.first)
        try await fixture.automations.delete(user.slug)

        try await store.allow(shown)
        #expect(deletions(fixture) == ["tracker"] && store.entry(named: "tracker") == nil)
        #expect(store.canUndoDelete("tracker"))
        try await store.undoDelete("tracker")
        #expect(store.entry(named: "tracker")?.allowed == Self.tracker && !store.snapshot.waits("tracker"))
        #expect(try await fixture.keychain.value(of: "tracker/KEY") == "kept")
        #expect(!store.canUndoDelete("tracker"))
        store.stop()
    }

    @Test("Declining a connection an agent added deletes it with its Undo")
    func agentAdditionDeclined() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await agentCalls(AutomationMCPTools.connectionSave, ["name": "NEW", "kind": "secret"], of: fixture)
        #expect(await eventually { requests(fixture).count == 1 })
        let notice = try #require(requests(fixture).first)
        #expect(notice.title == "Claude wants to add a connection · NEW")
        await fixture.app.decline(notice)
        #expect(store.entry(named: "NEW") == nil && deletions(fixture) == ["NEW"])
        try await store.undoDelete("NEW")
        #expect(fixture.app.waits(notice))
        store.stop()
    }

    @Test("An agent's delete of the connection it added is told as the agent's, the user's as their own")
    func deleteNamesItsAuthor() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await agentCalls(AutomationMCPTools.connectionSave, ["name": "NEW", "kind": "secret"], of: fixture)
        #expect(await eventually { store.entry(named: "NEW") != nil })
        try await agentCalls(AutomationMCPTools.connectionDelete, ["name": "NEW"], of: fixture)
        #expect(await eventually { deletions(fixture) == ["NEW"] })
        try await store.save(Self.tracker, replacing: nil)
        try await store.delete("tracker")
        let authors = deletionNotices(fixture).map { notice in
            if case .automation(.connectionDeleted(let name, _, let byAgent)) = notice.content {
                "\(name) \(byAgent) \(notice.content.awaitsReaction)"
            } else {
                ""
            }
        }
        #expect(Set(authors) == ["NEW true true", "tracker false false"])
        store.stop()
    }

    @Test("The user's own delete is told once, not again as the engine tells it")
    func ownDeleteToldOnce() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(Self.tracker, replacing: nil)
        try await store.delete("tracker")
        #expect(deletions(fixture) == ["tracker"])

        // Told after the delete: once the store took it, it took the engine's word on the delete too.
        let other = try await otherClient(of: fixture)
        let unused = Connection(name: "unused", kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:3/mcp")))
        _ = try await HostConnectionBook(client: other).save(unused, replacing: nil)
        #expect(await eventually { store.entry(named: "unused") != nil })
        #expect(deletions(fixture) == ["tracker"])
        await other.disconnect()
        store.stop()
    }

    /// The connections whose delete a notice told, wherever it went.
    private func deletions(_ fixture: AutomationsFixture) -> [String] {
        deletionNotices(fixture).compactMap { notice in
            if case .automation(.connectionDeleted(let name, _, _)) = notice.content { name } else { nil }
        }
    }

    private func deletionNotices(_ fixture: AutomationsFixture) -> [Notice] {
        let center = fixture.app.noticeCenter
        let all =
            center.history + center.stack(in: .settings)
            + fixture.app.appWindows.windows.flatMap { center.stack(in: .project($0.id)) }
        return all.filter { if case .automation(.connectionDeleted) = $0.content { true } else { false } }
    }

    /// Another client of this Mac's host, as an agent's MCP server or a second window is.
    private func otherClient(of fixture: AutomationsFixture) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: fixture.harness.thisMac.build,
                client: ClientInfo(kind: .mac, id: "other", name: "Other"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await fixture.harness.thisMac.connect())
        return client
    }
}
