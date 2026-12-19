import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarProtocol

/// A stored change whose outcome is unknown: it goes out again under its `requestKey` to the run it went to, and is
/// dropped only for another run.
@Suite(.hangGuard)
struct StoreChangesTests {
    private let base = HostClientTests()

    /// A change sent to `host`, which ran it and whose answer was lost: its outcome is unknown.
    private func unknownChange(
        on host: TestHost,
        failures: Failures
    ) async throws -> (HostClient, StoreChanges<Echo, Echo>) {
        let client = try await base.connected(to: host)
        let changes = StoreChanges<Echo, Echo>(client: client, method: { _ in "test.change" }, failed: failures.record)
        await host.setLosesChangeAnswers(true)
        let sending = Task { await changes.send(Echo(text: "add"), key: "project") }
        #expect(await eventually { await host.executions == 1 })
        await client.abandonPending()
        await sending.value
        #expect(changes.unconfirmed(of: "project") == [Echo(text: "add")])
        await host.setLosesChangeAnswers(false)
        return (client, changes)
    }

    @Test func aChangeWhoseOutcomeIsUnknownGoesAgainUnderItsKeyAndRunsOnce() async throws {
        let host = TestHost()
        let failures = Failures()
        let (_, changes) = try await unknownChange(on: host, failures: failures)
        await changes.sendUnconfirmed()
        #expect(changes.unconfirmed(of: nil).isEmpty)
        #expect(await host.executions == 1)
        let keys = await host.requestKeys
        #expect(keys.count == 2)
        #expect(Set(keys).count == 1)
        #expect(failures.methods.isEmpty)
    }

    @Test func withoutAConnectionAChangeWhoseOutcomeIsUnknownWaitsForTheRunItWentTo() async throws {
        let host = TestHost()
        let failures = Failures()
        let (client, changes) = try await unknownChange(on: host, failures: failures)
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        await changes.sendUnconfirmed()
        #expect(changes.unconfirmed(of: "project") == [Echo(text: "add")])
        #expect(failures.methods.isEmpty)

        try await base.reconnect(client, to: host)
        await changes.sendUnconfirmed()
        #expect(changes.unconfirmed(of: nil).isEmpty)
        #expect(await host.executions == 1)
        #expect(Set(await host.requestKeys).count == 1)
        #expect(failures.methods.isEmpty)
    }

    @Test func aChangeWhoseOutcomeIsUnknownIsDroppedForAnotherRunOfTheHost() async throws {
        let host = TestHost()
        let failures = Failures()
        let (client, changes) = try await unknownChange(on: host, failures: failures)
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        await host.restart()
        try await base.reconnect(client, to: host)
        await changes.sendUnconfirmed()
        #expect(changes.unconfirmed(of: nil).isEmpty)
        #expect(failures.methods == ["test.change"])
        #expect(await host.executions == 1)
        #expect(await host.requestKeys.count == 1)
    }

    @Test func aChangeWhoseOutcomeIsUnknownTakenByAnotherClientRunsOnce() async throws {
        let host = TestHost()
        let failures = Failures()
        let (_, changes) = try await unknownChange(on: host, failures: failures)
        let next = StoreChanges<Echo, Echo>(
            client: try await base.connected(to: host),
            method: { _ in "test.change" },
            failed: failures.record
        )
        await next.send(taken: changes.takeUnconfirmed())
        #expect(next.unconfirmed(of: nil).isEmpty)
        #expect(await host.executions == 1)
        #expect(Set(await host.requestKeys).count == 1)
        #expect(failures.methods.isEmpty)
    }

    @Test func aChangeGoesOutAsItIsPreparedWhenItIsSentNotWhenItWasMade() async throws {
        let host = TestHost()
        let client = try await base.connected(to: host)
        let suffix = Mutex("")
        let changes = StoreChanges<Echo, Echo>(
            client: client,
            method: { _ in "test.change" },
            prepare: { call, _ in Echo(text: call.text + suffix.withLock { $0 }) },
            failed: { _, _ in }
        )
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        await changes.send(Echo(text: "edit"), key: "project")
        suffix.withLock { $0 = " of #6" }
        #expect(changes.unconfirmed(of: "project") == [Echo(text: "edit of #6")])
        try await base.reconnect(client, to: host)
        await changes.sendUnconfirmed()
        #expect(await host.executions == 1)
        #expect(changes.unconfirmed(of: nil).isEmpty)
    }

    @Test func aFollowingTheHostFailedIsAskedAgainAndOnlyAHostWithoutEventsEndsIt() async throws {
        let host = TestHost()
        let client = try await base.connected(to: host)
        let changes = StoreChanges<Echo, Echo>(client: client, method: { _ in "test.change" }, failed: { _, _ in })
        let subscribes = { await host.methods.filter { $0 == RPCMethod.eventsSubscribe.name }.count }
        // An answer that did not fit a frame, say: the following goes on.
        await host.setSubscribeError(.internal)
        var keys = changes.changes(of: .reviewNotes).makeAsyncIterator()
        #expect(await eventually { await subscribes() == 1 })
        await host.setSubscribeError(nil)
        // The snapshot of the subscription asked again: any key may have changed.
        #expect(await keys.next() == .some(nil))
        #expect(await subscribes() == 2)

        let other = TestHost()
        await other.setSubscribeError(.versionMismatch)
        let older = StoreChanges<Echo, Echo>(
            client: try await base.connected(to: other),
            method: { _ in "test.change" },
            failed: { _, _ in }
        )
        var ended = older.changes(of: .reviewNotes).makeAsyncIterator()
        #expect(await ended.next() == nil)
    }
}

/// The calls a store said failed.
private final class Failures: Sendable {
    private let recorded = Mutex<[String]>([])

    var methods: [String] { recorded.withLock { $0 } }

    var record: CallFailure {
        { method, _ in self.recorded.withLock { $0.append(method) } }
    }
}
