import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

private let session = "6c1d2e3f-4a5b-4c6d-8e7f-9a0b1c2d3e4f"

@Suite("Following a host's agents", .hangGuard)
struct AgentNoticesTests {
    private func connected(
        to host: TestHost,
        configuration: HostClient.Configuration = .init()
    ) async throws -> HostClient {
        let client = HostClient(identity: HostClientTests.identity, configuration: configuration)
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        await host.accept(hostEnd)
        try await client.connect(over: clientEnd)
        return client
    }

    /// The notice of the start of the agent in pane `number`, as the host publishes it.
    private func prompt(_ number: Int) throws -> JSONValue {
        let event = AgentEvent(
            agent: .claude,
            paneID: "pane-\(number)",
            sessionID: session,
            kind: .sessionStarted(reason: .startup, title: nil)
        )
        return try JSONValue(encoding: AgentNotice.event(event))
    }

    @Test("A notice that does not read is a trouble for the log, and the notices after it still come")
    func unreadableNotice() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        await host.publish(.agents, payload: .string("not a notice"))
        await host.publish(.agents, payload: try prompt(1))
        var deliveries = client.agentNotices(of: host.hostId).makeAsyncIterator()
        guard case .trouble? = await deliveries.next() else {
            Issue.record("no trouble for the unreadable notice")
            return
        }
        guard case .notice(.event(let event))? = await deliveries.next() else {
            Issue.record("no notice after it")
            return
        }
        #expect(event.paneID == "pane-1")
    }

    @Test("A failed subscription is asked again from its place after growing pauses, told on change; no topic ends it")
    func failedSubscriptionIsAskedAgain() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        await host.publish(.agents, payload: try prompt(1))
        await host.setSubscribeError(.internal)
        var deliveries = client.agentNotices(of: host.hostId, retryDelay: .milliseconds(50)).makeAsyncIterator()
        guard case .trouble? = await deliveries.next() else {
            Issue.record("no trouble for the failed subscription")
            return
        }
        // Asked again after 50, 100 and 200 ms meanwhile, and told once.
        try await Task.sleep(for: .milliseconds(400))
        await host.setSubscribeError(nil)
        var told: [String] = []
        var troubles: [String] = []
        while told.isEmpty, let delivery = await deliveries.next() {
            if case .notice(.event(let event)) = delivery { told.append(event.paneID ?? "") }
            if case .trouble(let trouble) = delivery { troubles.append(trouble) }
        }
        #expect(told == ["pane-1"])
        #expect(troubles == ["Following the agents works again."])

        let other = TestHost()
        await other.setSubscribeError(.versionMismatch)
        let refused = try await connected(to: other)
        var ended = refused.agentNotices(of: other.hostId, retryDelay: .milliseconds(50)).makeAsyncIterator()
        #expect(await ended.next() == nil)
    }

    @Test("A journal that lost the subscriber's place gives the last of each agent")
    func snapshotAfterAGap() async throws {
        let host = TestHost(journalCapacity: 2)
        let records = [
            AgentRecord(
                agentID: "pane-1",
                sessionID: session,
                status: .needsYou,
                usage: AgentUsage(model: "Opus"),
                at: Date(timeIntervalSince1970: 1_800_000_000)
            )
        ]
        await host.setSnapshotPayload(try JSONValue(encoding: records))
        for number in 1...4 { await host.publish(.agents, payload: try prompt(number)) }
        let client = try await connected(to: host)
        var deliveries = client.agentNotices(of: host.hostId).makeAsyncIterator()
        #expect(await deliveries.next() == .snapshot(records))
    }

    @Test("A follower that fell behind a small backlog goes on where it stopped and loses no notice")
    func laggedFollowerLosesNothing() async throws {
        var configuration = HostClient.Configuration()
        configuration.subscriptionBacklog = 2
        let host = TestHost(journalCapacity: 1000)
        let count = 200
        // All in the replay of one subscription, handed on at once: far more than the backlog.
        for number in 1...count { await host.publish(.agents, payload: try prompt(number)) }
        let client = try await connected(to: host, configuration: configuration)
        let deliveries = client.agentNotices(of: host.hostId)
        var told: [String] = []
        for await delivery in deliveries {
            if case .notice(.event(let event)) = delivery { told.append(event.paneID ?? "") }
            if told.count == count { break }
        }
        #expect(told == (1...count).map { "pane-\($0)" })
        // It did fall behind: it subscribed again.
        #expect(await host.methods.filter { $0 == RPCMethod.eventsSubscribe.name }.count > 1)
    }
}
