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
        try await host.publish(.agents, payload: .string("not a notice"))
        try await host.publish(.agents, payload: try prompt(1))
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
        try await host.publish(.agents, payload: try prompt(1))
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
            if case .trouble(let trouble, _) = delivery { troubles.append(trouble) }
        }
        #expect(told == ["pane-1"])
        #expect(troubles == ["Following the agents works again."])

        let other = TestHost()
        await other.setSubscribeError(.versionMismatch)
        let refused = try await connected(to: other)
        var ended = refused.agentNotices(of: other.hostId, retryDelay: .milliseconds(50)).makeAsyncIterator()
        #expect(await ended.next() == nil)
    }

    @Test("What the host told before the following's connection comes as earlier; what it told after, as news")
    func earlierNotices() async throws {
        let host = TestHost()
        await host.setHostTime(Timestamp(rawValue: 1000))
        try await host.publish(.agents, payload: try prompt(1), at: Timestamp(rawValue: 999))
        let client = try await connected(to: host)
        var deliveries = client.agentNotices(of: host.hostId).makeAsyncIterator()
        guard case .earlier(.event(let earlier))? = await deliveries.next() else {
            Issue.record("the notice from before the connection is not earlier")
            return
        }
        #expect(earlier.paneID == "pane-1")
        try await host.publish(.agents, payload: try prompt(2), at: Timestamp(rawValue: 1000))
        guard case .notice(.event(let news))? = await deliveries.next() else {
            Issue.record("the notice after the connection is not news")
            return
        }
        #expect(news.paneID == "pane-2")
    }

    @Test("Each delivery carries the handshake of the connection that answered its subscription")
    func deliveriesCarryTheirHandshake() async throws {
        let host = TestHost()
        await host.setHostTime(Timestamp(rawValue: 1000))
        try await host.publish(.agents, payload: try prompt(1), at: Timestamp(rawValue: 999))
        let client = try await connected(to: host)
        var deliveries = await client.eventsWithHandshake([.agents]).makeAsyncIterator()
        #expect(try await deliveries.next()?.handshake == Timestamp(rawValue: 1000))
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        await host.setHostTime(Timestamp(rawValue: 2000))
        try await reconnect(client, to: host)
        try await host.publish(.agents, payload: try prompt(2), at: Timestamp(rawValue: 2001))
        #expect(try await deliveries.next()?.handshake == Timestamp(rawValue: 2000))
    }

    @Test("Earlier stays what came before the following's first connection: what came during a drop after it is news")
    func earlierStaysWithTheFirstConnection() async throws {
        let host = TestHost()
        await host.setHostTime(Timestamp(rawValue: 1000))
        try await host.publish(.agents, payload: try prompt(1), at: Timestamp(rawValue: 999))
        let client = try await connected(to: host)
        var deliveries = client.agentNotices(of: host.hostId).makeAsyncIterator()
        guard case .earlier(.event(let earlier))? = await deliveries.next() else {
            Issue.record("the notice from before the connection is not earlier")
            return
        }
        #expect(earlier.paneID == "pane-1")
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        try await host.publish(.agents, payload: try prompt(2), at: Timestamp(rawValue: 1500))
        await host.setHostTime(Timestamp(rawValue: 2000))
        try await reconnect(client, to: host)
        guard case .notice(.event(let news))? = await deliveries.next() else {
            Issue.record("the notice of the drop is not news")
            return
        }
        #expect(news.paneID == "pane-2")
    }

    @Test("A new client of the host keeps where the first one's earlier notices ended: what came between is news")
    func earlierEndsWhereTheFirstClientsDid() async throws {
        let host = TestHost()
        let since = AgentNoticesSince()
        await host.setHostTime(Timestamp(rawValue: 1000))
        try await host.publish(.agents, payload: try prompt(1), at: Timestamp(rawValue: 999))
        let first = try await connected(to: host)
        var firstDeliveries = first.agentNotices(of: host.hostId, since: since).makeAsyncIterator()
        guard case .earlier? = await firstDeliveries.next() else {
            Issue.record("the notice from before the first client is not earlier")
            return
        }
        await host.drop()
        #expect(await eventually { await first.state == .disconnected })
        try await host.publish(.agents, payload: try prompt(2), at: Timestamp(rawValue: 1500))
        await host.setHostTime(Timestamp(rawValue: 2000))

        let second = try await connected(to: host)
        var deliveries = second.agentNotices(of: host.hostId, since: since).makeAsyncIterator()
        guard case .earlier(.event(let earlier))? = await deliveries.next(),
            case .notice(.event(let news))? = await deliveries.next()
        else {
            Issue.record("the second client does not keep where earlier notices end")
            return
        }
        #expect(earlier.paneID == "pane-1")
        #expect(news.paneID == "pane-2")
    }

    private func reconnect(_ client: HostClient, to host: TestHost) async throws {
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        await host.accept(hostEnd)
        try await client.connect(over: clientEnd)
    }

    @Test("A journal that lost the subscriber's place gives the last of each agent this build knows")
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
        let known = try #require(try JSONValue(encoding: records).arrayValue)
        await host.setSnapshotPayload(.array(known + [["planet": "Mars"]]))
        for number in 1...4 { try await host.publish(.agents, payload: try prompt(number)) }
        let client = try await connected(to: host)
        var deliveries = client.agentNotices(of: host.hostId).makeAsyncIterator()
        #expect(await deliveries.next() == .snapshot(records))
    }

    @Test("A record carries the hold of the agent's turn; one of a host that tells no hold reads, with none")
    func recordHold() throws {
        var hold = AgentHold()
        hold.workspaces = 2
        hold.names = ["ws-1", "ws-2"]
        hold.wakeOpen = true
        hold.awaitedWake = UUID()
        hold.childLimitInTurn = UsageLimit(resetsAt: Date(timeIntervalSince1970: 1_800_000_000))
        let record = AgentRecord(
            agentID: "pane-1",
            sessionID: session,
            status: .done,
            hold: hold,
            usage: nil,
            at: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let json = try JSONValue(encoding: record)
        #expect(try json.decode(AgentRecord.self) == record)
        var older = try #require(json.objectValue)
        #expect(older.removeValue(forKey: "hold") != nil)
        let read = try JSONValue.object(older).decode(AgentRecord.self)
        #expect(read.hold == nil)
        #expect(read.status == .done)
    }

    @Test func recordOfAHostThatDoesNotTellTheAgentsKindStillReads() throws {
        let record = AgentRecord(
            agentID: "pane-1",
            agent: .codex,
            sessionID: session,
            status: .working,
            usage: nil,
            at: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let json = try JSONValue(encoding: record)
        #expect(try json.decode(AgentRecord.self) == record)
        var older = try #require(json.objectValue)
        #expect(older.removeValue(forKey: "agent") == "codex")
        #expect(try JSONValue.object(older).decode(AgentRecord.self).agent == nil)
    }

    @Test func recordOfAHostThatTellsNoBackgroundWorkStillReads() throws {
        var record = AgentRecord(
            agentID: "pane-1",
            sessionID: session,
            status: .working,
            usage: nil,
            at: Date(timeIntervalSince1970: 1_800_000_000)
        )
        record.background = StandingBackground(agents: ["a1"], tasks: ["b1": RunningTask(kind: .shell)])
        let json = try JSONValue(encoding: record)
        #expect(try json.decode(AgentRecord.self) == record)
        var older = try #require(json.objectValue)
        #expect(older.removeValue(forKey: "background") != nil)
        #expect(try JSONValue.object(older).decode(AgentRecord.self).background == nil)
    }

    @Test("A follower that fell behind a small backlog goes on where it stopped and loses no notice")
    func laggedFollowerLosesNothing() async throws {
        var configuration = HostClient.Configuration()
        configuration.subscriptionBacklog = 2
        let host = TestHost(journalCapacity: 1000)
        let count = 200
        // All in the replay of one subscription, handed on at once: far more than the backlog.
        for number in 1...count { try await host.publish(.agents, payload: try prompt(number)) }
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

    @Test("A caller that stops taking notices makes its subscription fall behind; it goes on where it stopped")
    func slowCallerLags() async throws {
        var configuration = HostClient.Configuration()
        configuration.subscriptionBacklog = 4
        let host = TestHost(journalCapacity: 1000)
        let client = try await connected(to: host, configuration: configuration)
        var deliveries = client.agentNotices(of: host.hostId).makeAsyncIterator()
        try await host.publish(.agents, payload: try prompt(1))
        guard case .notice? = await deliveries.next() else {
            Issue.record("no first notice")
            return
        }
        let count = 40
        for number in 2...count { try await host.publish(.agents, payload: try prompt(number)) }
        #expect(await eventually { await host.subscribed.isEmpty })
        var told: [String] = []
        while told.count < count - 1, let delivery = await deliveries.next() {
            if case .notice(.event(let event)) = delivery { told.append(event.paneID ?? "") }
        }
        #expect(told == (2...count).map { "pane-\($0)" })
    }
}
