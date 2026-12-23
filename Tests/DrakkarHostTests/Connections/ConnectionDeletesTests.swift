import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// The Undo of a deleted connection on the user's Mac, kept by its engine: the connection leaves the files at once,
/// its values only when the Undo ends, and `connectionBook` tells each step to every client.
@Suite("The engine's Undo of deleted connections", .hangGuard)
struct ConnectionDeletesTests {
    private static let root = "/Users/u/shop"

    /// The engine over a book of `OWN` and `FREE`, both bound to ``root`` and set, a value no connection names left
    /// from an earlier launch, and a client subscribed to `connectionBook`.
    private struct Fixture {
        let host: InProcessHost
        let client: HostClient
        let book: MemoryConnectionsBook
        var deliveries: AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator

        init(window: Duration = RemovedConnection.undoWindow) async throws {
            let bound = ConnectionBinding(projects: [ConnectionDeletesTests.root])
            book = MemoryConnectionsBook(
                [Connection(name: "OWN", kind: .secret), Connection(name: "FREE", kind: .secret)],
                bindings: ConnectionBindings(connections: ["OWN": bound, "FREE": bound]),
                values: [
                    SecretKey(connection: "OWN", name: "OWN"), SecretKey(connection: "FREE", name: "FREE"),
                    SecretKey(connection: "GONE", name: "GONE"),
                ]
            )
            host = InProcessHost(book: book, connectionUndoWindow: window)
            client = HostClient(
                identity: HostClient.Identity(
                    build: "test-build",
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                )
            )
            _ = try await client.connect(over: await host.connect())
            let place = AgentWorkspace(project: ConnectionDeletesTests.root, folder: ConnectionDeletesTests.root)
            _ = try await client.call(.agentPlace, AgentPlacement(agentID: "main", workspace: place))
            deliveries = await client.events([.connectionBook]).makeAsyncIterator()
        }

        var engine: HostEngine { host.engine }

        func hasValues(of name: String) -> Bool {
            book.state.withLock { $0.values.contains { $0.connection == name } }
        }

        /// The next delivery, which must be an event.
        mutating func nextEvent() async throws -> HostEvent {
            guard case .event(let event)? = try await deliveries.next() else {
                Issue.record("No event came")
                throw CancellationError()
            }
            return event
        }

        /// The topic's state as the next delivery, which must be a snapshot, tells it.
        mutating func nextSnapshot() async throws -> ConnectionBookSnapshot {
            guard case .snapshot(_, let topics)? = try await deliveries.next(),
                let payload = topics.first(where: { $0.topic == .connectionBook })?.payload
            else {
                Issue.record("No snapshot came")
                throw CancellationError()
            }
            return try payload.decode(ConnectionBookSnapshot.self)
        }

        func agentAdds(_ name: String) async throws {
            let author = AgentChangeAuthor(agent: .claude, place: "shop", savedAt: Date())
            try book.state.withLock { state in
                let index = try #require(state.snapshot.entries.firstIndex { $0.name == name })
                state.snapshot.entries[index].allowed = nil
                let added = try #require(state.snapshot.entries[index].current)
                let change = ConnectionChange(connection: name, kind: .add(added))
                state.snapshot.requests.append(ConnectionRequest(by: author, change))
            }
        }

        /// Deletes `name` as the agent of ``root`` does.
        func agentDeletes(_ name: String) async throws -> AgentToolAnswer {
            try await client.agentTool(
                AgentToolParams(
                    agentID: "main",
                    tool: AutomationMCPTools.connectionDelete,
                    arguments: ["name": .string(name)],
                    context: .pane(.connection(ConnectionToolFacts(users: [])))
                )
            )
        }
    }

    @Test("Values no connection names go at the start, once")
    func leftValuesGoAtStart() async throws {
        let fixture = try await Fixture()
        #expect(await eventually { !fixture.hasValues(of: "GONE") })
        try await fixture.agentAdds("FREE")
        _ = try await fixture.agentDeletes("FREE")
        #expect(fixture.book.state.withLock { $0.leftRemovals } == 1)
        #expect(fixture.hasValues(of: "FREE"))
    }

    @Test("An agent's delete goes through the Undo: told with its end and who, its values kept, then put back")
    func undoWithinTheWindow() async throws {
        var fixture = try await Fixture()
        #expect(try await fixture.nextSnapshot().deleting.isEmpty)
        try await fixture.agentAdds("FREE")
        let answer = try await fixture.agentDeletes("FREE")
        #expect(!answer.isError, "\(answer.text)")
        #expect(answer.text.contains("undo"), "\(answer.text)")
        let deleted = try await fixture.nextEvent()
        #expect(deleted.key == "FREE")
        guard case .connectionDeleted(let deletion) = deleted.body else {
            Issue.record("Not a delete: \(deleted.body)")
            return
        }
        #expect(deletion.by?.agent == .claude && deletion.by?.place == "shop" && deletion.origin == nil)
        #expect(deletion.until.date > Date().addingTimeInterval(100))
        #expect(try await fixture.book.snapshot().entry(named: "FREE") == nil)
        #expect(fixture.hasValues(of: "FREE"))

        try await fixture.engine.undoConnectionDelete("FREE", origin: nil)
        let ended = try await fixture.nextEvent()
        #expect(ended.key == "FREE" && ended.body == .connectionDeleteEnded(ConnectionDeleteEnd(undone: true)))
        let back = try await fixture.book.snapshot()
        #expect(back.isAddedByAgent("FREE"))
        #expect(back.reaches("FREE", as: .agent(.project(Self.root))))
        #expect(fixture.hasValues(of: "FREE"))
        await #expect(throws: ConnectionsBookError.self) {
            try await fixture.engine.undoConnectionDelete("FREE", origin: nil)
        }
    }

    @Test("A stop leaves a deleted connection's values for the next start and takes back what a form left unsaved")
    func stop() async throws {
        let fixture = try await Fixture()
        #expect(await eventually { !fixture.hasValues(of: "GONE") })
        try await fixture.engine.deleteConnection("FREE", by: nil, origin: "mac-1")
        let book = HostConnectionBook(client: fixture.client)
        let added = Connection(name: "NEW", kind: .secret)
        _ = try await book.stage([ConnectionAddition(connection: added, values: ["NEW": SecretValue("typed")])])
        let key = ["OWN": SecretValue("new")]
        let owned = Connection(name: "OWN", kind: .secret)
        fixture.book.state.withLock { _ = $0.values.remove(SecretKey(connection: "OWN", name: "OWN")) }
        _ = try await book.stageKey(key, of: owned, replacing: owned)
        #expect(fixture.hasValues(of: "NEW") && fixture.hasValues(of: "OWN"))

        await fixture.engine.stop()
        #expect(fixture.hasValues(of: "FREE"))
        #expect(!fixture.hasValues(of: "NEW") && !fixture.hasValues(of: "OWN"))
        #expect(fixture.book.state.withLock { $0.erased } == ["NEW"])
    }

    @Test("The values go only when the window ends, and the Undo with them")
    func valuesGoAfterTheWindow() async throws {
        var fixture = try await Fixture(window: .milliseconds(200))
        _ = try await fixture.nextSnapshot()
        try await fixture.engine.deleteConnection("FREE", by: nil, origin: "mac-1")
        let deleted = try await fixture.nextEvent()
        guard case .connectionDeleted(let deletion) = deleted.body else {
            Issue.record("Not a delete: \(deleted.body)")
            return
        }
        #expect(deletion.by == nil && deletion.origin == "mac-1")
        #expect(fixture.hasValues(of: "FREE"))
        let ended = try await fixture.nextEvent()
        #expect(ended.key == "FREE" && ended.body == .connectionDeleteEnded(ConnectionDeleteEnd(undone: false)))
        #expect(await eventually { !fixture.hasValues(of: "FREE") })
        #expect(fixture.book.state.withLock { $0.erased } == ["FREE"])
        await #expect(throws: ConnectionsBookError.self) {
            try await fixture.engine.undoConnectionDelete("FREE", origin: nil)
        }
    }

    @Test("A name taken again ends the deletion first: the new connection gets none of the old values")
    func nameReuseEndsTheDeletion() async throws {
        var fixture = try await Fixture()
        _ = try await fixture.nextSnapshot()
        try await fixture.engine.deleteConnection("FREE", by: nil, origin: nil)
        _ = try await fixture.nextEvent()
        let snapshot = await fixture.engine.isolated { $0.connections.bookSnapshot }
        #expect(try snapshot.decode(ConnectionBookSnapshot.self).deleting.map(\.name) == ["FREE"])

        let saved = try await fixture.client.agentTool(
            AgentToolParams(
                agentID: "main",
                tool: AutomationMCPTools.connectionSave,
                arguments: ["name": "FREE", "kind": "secret"],
                context: .pane(.connection(ConnectionToolFacts(users: [])))
            )
        )
        #expect(!saved.isError, "\(saved.text)")
        let ended = try await fixture.nextEvent()
        #expect(ended.key == "FREE" && ended.body == .connectionDeleteEnded(ConnectionDeleteEnd(undone: false)))
        #expect(fixture.book.state.withLock { $0.erased } == ["FREE"])
        #expect(!fixture.hasValues(of: "FREE"))
        let changed = try await fixture.nextEvent()
        guard case .connectionsChanged(let change) = changed.body else {
            Issue.record("Not a change: \(changed.body)")
            return
        }
        #expect(change.renames.isEmpty && change.asked?.agentID == "main")
        let after = await fixture.engine.isolated { $0.connections.bookSnapshot }
        #expect(try after.decode(ConnectionBookSnapshot.self).deleting.isEmpty)
    }

    @Test("A rename onto a deleted name ends that deletion before the values move")
    func renameOntoADeletedName() async throws {
        var fixture = try await Fixture()
        _ = try await fixture.nextSnapshot()
        try await fixture.engine.deleteConnection("FREE", by: nil, origin: nil)
        _ = try await fixture.nextEvent()
        let freeing = await fixture.engine.isolated { $0.connections.freeingDeletedNames(on: $0) }
        let renames = try await fixture.book.rename("OWN", to: "FREE", freeing: freeing)
        #expect(renames == [ConnectionRename(from: "OWN", to: "FREE")])
        #expect(fixture.book.state.withLock { $0.erased } == ["FREE"])
        #expect(fixture.book.state.withLock { $0.values } == [SecretKey(connection: "FREE", name: "FREE")])
    }
}
