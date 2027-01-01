import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@Suite(.hangGuard)
struct HostClientTests {
    static let identity = HostClient.Identity(
        build: "100",
        client: ClientInfo(kind: .mac, id: "mac-1", name: "Mac"),
        requiresExactBuild: true
    )

    /// A client connected to `host` over a fresh in-memory pair.
    func connected(
        to host: TestHost,
        configuration: HostClient.Configuration = .init()
    ) async throws -> HostClient {
        let client = HostClient(identity: Self.identity, configuration: configuration)
        try await reconnect(client, to: host)
        return client
    }

    func reconnect(
        _ client: HostClient,
        to host: TestHost,
        configuration: FrameConnection.Configuration = .init()
    ) async throws {
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        await host.accept(hostEnd, configuration: configuration)
        try await client.connect(over: clientEnd)
    }

    @Test func handshakeThenCalls() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        guard case .connected(let result, .compatible) = await client.state else {
            Issue.record("not connected: \(await client.state)")
            return
        }
        #expect(result.hostId == host.hostId)
        #expect(try await client.call(.echo, Echo(text: "hi")) == Echo(text: "hi"))
        #expect(await host.methods == ["host.initialize", "test.echo"])
    }

    @Test func manyConcurrentCallsGetTheirOwnAnswers() async throws {
        let client = try await connected(to: TestHost())
        let answers = try await withThrowingTaskGroup(of: Echo.self) { group in
            for index in 0..<50 {
                group.addTask { try await client.call(.echo, Echo(text: "\(index)")) }
            }
            return try await group.reduce(into: Set<String>()) { $0.insert($1.text) }
        }
        #expect(answers == Set((0..<50).map(String.init)))
    }

    @Test func hostErrorReachesTheCaller() async throws {
        let client = try await connected(to: TestHost())
        await #expect(throws: HostError.busy(.agentRunning)) { try await client.call(.fail, Echo(text: "")) }
    }

    @Test func methodTheHostLacksIsAVersionMismatch() async throws {
        let client = try await connected(to: TestHost())
        await #expect(throws: HostError.versionMismatch) { try await client.call(.unknown, Echo(text: "")) }
    }

    @Test func clientNobodyHoldsEndsItsConnection() async throws {
        let host = TestHost()
        var client: HostClient? = try await connected(to: host)
        let states = try #require(client).stateChanges
        client = nil
        #expect(await eventually { await host.connection?.end != nil })
        for await _ in states {}
    }

    @Test func everyFollowerOfTheStatesGetsTheOneNowAndEachChange() async throws {
        let host = TestHost()
        let client = HostClient(identity: Self.identity)
        var first = await client.states().makeAsyncIterator()
        var second = await client.states().makeAsyncIterator()
        #expect(await first.next() == .disconnected)
        #expect(await second.next() == .disconnected)
        try await reconnect(client, to: host)
        let isConnected: (HostClient.State?) -> Bool = { if case .connected = $0 { true } else { false } }
        #expect(isConnected(await first.next()))
        #expect(isConnected(await second.next()))
        #expect(await client.answers(within: .seconds(30)))
        await host.drop()
        #expect(await first.next() == .disconnected)
        #expect(await !client.answers(within: .seconds(30)))
    }

    @Test func callWhileDisconnectedFailsAtOnce() async throws {
        let client = HostClient(identity: Self.identity)
        await #expect(throws: HostError.offline) { try await client.call(.echo, Echo(text: "")) }
    }

    @Test func hostOfAnotherBuildTakesOnlyHostCalls() async throws {
        let client = try await connected(to: TestHost(build: "99"))
        guard case .connected(_, .hostUpdateNeeded) = await client.state else {
            Issue.record("expected hostUpdateNeeded, got \(await client.state)")
            return
        }
        await #expect(throws: HostError.versionMismatch) { try await client.call(.echo, Echo(text: "")) }
        #expect(try await client.call(.hostEcho, Echo(text: "update")) == Echo(text: "update"))
    }

    @Test func cancellingFailsTheCallAndTellsTheHost() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        let call = Task { try await client.call(.slow, Echo(text: "")) }
        #expect(await eventually { await host.methods.contains("test.slow") })
        call.cancel()
        await #expect(throws: HostError.cancelled) { try await call.value }
        #expect(await eventually { await host.cancelled == [RequestID(rawValue: 2)] })
    }

    @Test func changeInFlightIsRepeatedWithItsKeyAndRunsOnce() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        await host.setLosesChangeAnswers(true)
        let call = Task { try await client.call(.change, Echo(text: "commit")) }
        #expect(await eventually { await host.executions == 1 })
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        await host.setLosesChangeAnswers(false)
        try await reconnect(client, to: host)
        #expect(try await call.value == Echo(text: "commit #1"))
        let keys = await host.requestKeys
        #expect(keys.count == 2)
        #expect(Set(keys).count == 1)
        #expect(await host.executions == 1)
    }

    @Test func aCallForThisMomentNeverGoesOutAgain() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        await host.setLosesChangeAnswers(true)
        let call = Task { try await client.callOnce(.change, Echo(text: "key")) }
        #expect(await eventually { await host.executions == 1 })
        await host.drop()
        await #expect(throws: HostError.outcomeUnknown) { try await call.value }
        await #expect(throws: HostError.offline) { try await client.callOnce(.change, Echo(text: "key")) }
        await host.setLosesChangeAnswers(false)
        try await reconnect(client, to: host)
        #expect(try await client.callOnce(.change, Echo(text: "key")) == Echo(text: "key #2"))
        #expect(await host.executions == 2)
        #expect(await host.requestKeys.count == 2)
    }

    @Test func cancellingAChangeThatWentOutLeavesItsOutcomeUnknown() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        await host.setLosesChangeAnswers(true)
        let call = Task { try await client.call(.change, Echo(text: "commit")) }
        #expect(await eventually { await host.executions == 1 })
        call.cancel()
        await #expect(throws: HostError.outcomeUnknown) { try await call.value }
    }

    @Test func abandoningAChangeThatWentOutLeavesItsOutcomeUnknown() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        await host.setLosesChangeAnswers(true)
        let call = Task { try await client.call(.change, Echo(text: "commit")) }
        #expect(await eventually { await host.executions == 1 })
        await client.abandonPending()
        await #expect(throws: HostError.outcomeUnknown) { try await call.value }
    }

    @Test func openedStreamReadsInOneLine() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        let sending = Task { try await host.stream(5, kibibytes: 100) }
        var received = 0
        for try await chunk in try await client.open(.download, Echo(text: "")).stream {
            received += chunk.bytes.count
        }
        try await sending.value
        #expect(received == 100 * 1024)
    }

    @Test func subscriberThatFallsBehindEndsAndResumesWhereItStopped() async throws {
        var configuration = HostClient.Configuration()
        configuration.subscriptionBacklog = 8
        let host = TestHost()
        let client = try await connected(to: host, configuration: configuration)
        let deliveries = await client.events([.agents])
        #expect(await eventually { await host.subscribed == [.agents] })
        for _ in 0...configuration.subscriptionBacklog {
            try await host.publish(.agents)
        }
        // Read only once the client gave up on the subscriber: a reader started earlier would keep up.
        #expect(await eventually { await host.subscribed.isEmpty })
        var taken: [EventDelivery] = []
        var lagged: SubscriptionLagged?
        do {
            for try await delivery in deliveries {
                taken.append(delivery)
            }
        } catch let error as SubscriptionLagged {
            lagged = error
        }
        let stopped = try #require(lagged?.position)
        #expect(stopped == taken.last?.position)
        var resumed = await client.events([.agents], after: stopped).makeAsyncIterator()
        guard case .event(let next)? = try await resumed.next() else {
            Issue.record("expected the next event, not a snapshot")
            return
        }
        #expect(next.seq == stopped.seq + 1)
    }

    @Test("A follower whose caller stops taking deliveries falls behind and goes on where it stopped")
    func followerThatFallsBehindResumes() async throws {
        var configuration = HostClient.Configuration()
        configuration.subscriptionBacklog = 4
        let host = TestHost()
        let client = try await connected(to: host, configuration: configuration)
        var deliveries = client.follow([.agents], afterLag: .whereItStopped).makeAsyncIterator()
        guard case .snapshot? = await deliveries.next() else {
            Issue.record("expected the snapshot first")
            return
        }
        let count = 20
        for _ in 0..<count { try await host.publish(.agents) }
        #expect(await eventually { await host.subscribed.isEmpty })
        var seqs: [UInt64] = []
        while seqs.count < count, let delivery = await deliveries.next() {
            if case .event(let event) = delivery { seqs.append(event.seq) }
        }
        #expect(seqs == Array(1...UInt64(count)))
    }

    @Test func followerOfAClosedTopicEndsAndAsksOnce() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        await host.setSubscribeError(.unauthorized)
        var deliveries = client.follow([.flows], afterLag: .whereItStopped, retryDelay: .milliseconds(1))
            .makeAsyncIterator()
        #expect(await deliveries.next() == nil)
        #expect(await host.methods.filter { $0 == RPCMethod.eventsSubscribe.name }.count == 1)
    }

    @Test func followerStartsWhereAnEarlierOneStopped() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        for _ in 1...3 { try await host.publish(.agents) }
        let taken = EventPosition(hostId: host.hostId, runId: await host.runId, seq: 2)
        var deliveries = client.follow([.agents], after: taken, afterLag: .whereItStopped).makeAsyncIterator()
        guard case .event(let next)? = await deliveries.next() else {
            Issue.record("expected the event after the place, not a snapshot")
            return
        }
        #expect(next.seq == 3)
        await host.restart()
        let another = HostClient(identity: Self.identity)
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        await host.accept(hostEnd)
        try await another.connect(over: clientEnd)
        var afresh = another.follow([.agents], after: taken, afterLag: .whereItStopped).makeAsyncIterator()
        guard case .snapshot? = await afresh.next() else {
            Issue.record("expected the snapshot of the host's new run")
            return
        }
    }

    @Test func readInFlightIsRepeatedAfterReconnect() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        let call = Task { try await client.call(.slow, Echo(text: "")) }
        #expect(await eventually { await host.methods.contains("test.slow") })
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        try await reconnect(client, to: host)
        #expect(await eventually { await host.methods.filter { $0 == "test.slow" }.count == 2 })
        await client.abandonPending()
        await #expect(throws: HostError.offline) { try await call.value }
    }

    @Test func anotherHostThanTheExpectedOneIsHungUpOnBeforeAnythingGoesToIt() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        let wakes = Wakes()
        let connections = await client.connections()
        let follower = Task {
            for await _ in connections { await wakes.add() }
        }
        defer { follower.cancel() }
        #expect(await eventually { await wakes.count == 1 })
        let call = Task { try await client.call(.slow, Echo(text: "")) }
        #expect(await eventually { await host.methods.contains("test.slow") })
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })

        let other = TestHost(hostId: HostID(rawValue: "host-2"))
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        await other.accept(hostEnd, configuration: FrameConnection.Configuration())
        let handshake = try await client.connect(over: clientEnd, expecting: host.hostId)
        guard case .anotherHost(let answer) = handshake else {
            Issue.record("expected another host, got \(handshake)")
            return
        }
        #expect(answer.hostId == other.hostId)
        #expect(await client.state == .disconnected)
        // The read waiting for a connection did not go to it, and nothing else did either.
        #expect(await other.methods == ["host.initialize"])
        #expect(await wakes.count == 1)
        try await reconnect(client, to: host)
        #expect(await eventually { await host.methods.filter { $0 == "test.slow" }.count == 2 })
        #expect(await eventually { await wakes.count == 2 })
        #expect(await wakes.count == 2)
        await client.abandonPending()
        await #expect(throws: HostError.offline) { try await call.value }
    }

    @Test func eventsResumeFromTheirSeqAfterReconnect() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        guard case .snapshot(let position, let snapshots)? = try await deliveries.next() else {
            Issue.record("the first delivery is not a snapshot")
            return
        }
        #expect(position.seq == 0)
        #expect(snapshots.map(\.topic) == [.agents])
        try await host.publish(.inbox)
        try await host.publish(.agents)
        #expect(try await deliveries.next()?.seq == 2)
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        try await host.publish(.agents)
        try await host.publish(.agents)
        try await reconnect(client, to: host)
        #expect(try await deliveries.next()?.seq == 3)
        #expect(try await deliveries.next()?.seq == 4)
        #expect(await eventually { await host.subscribed == [.agents] })
        try await host.publish(.agents)
        #expect(try await deliveries.next()?.seq == 5)
    }

    @Test func eventsBeyondTheJournalComeAsASnapshot() async throws {
        let host = TestHost(journalCapacity: 2)
        let client = try await connected(to: host)
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        _ = try await deliveries.next()
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        for _ in 0..<5 {
            try await host.publish(.agents)
        }
        try await reconnect(client, to: host)
        guard case .snapshot(let position, _)? = try await deliveries.next() else {
            Issue.record("expected a snapshot after the journal moved on")
            return
        }
        #expect(position.seq == 5)
    }

    @Test func restartedHostSendsASnapshotRatherThanTheTailOfItsNewRun() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        _ = try await deliveries.next()
        for _ in 0..<2 {
            try await host.publish(.agents)
        }
        #expect(try await deliveries.next()?.seq == 1)
        #expect(try await deliveries.next()?.seq == 2)
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        // The new run counts from 1 again and goes past where the subscriber stopped: its tail after 2 would
        // skip the run's first two events.
        await host.restart()
        for _ in 0..<4 {
            try await host.publish(.agents)
        }
        try await reconnect(client, to: host)
        guard case .snapshot(let position, _)? = try await deliveries.next() else {
            Issue.record("expected a snapshot from the host's new run")
            return
        }
        #expect(position.seq == 4)
        #expect(position.runId == (await host.runId))
        try await host.publish(.agents)
        #expect(
            try await deliveries.next()?.position == EventPosition(hostId: host.hostId, runId: await host.runId, seq: 5)
        )
    }

    @Test func endingTheLastSubscriptionUnsubscribes() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        let reader = Task {
            for try await _ in await client.events([.inbox]) {}
        }
        #expect(await eventually { await host.subscribed == [.inbox] })
        reader.cancel()
        #expect(await eventually { await host.subscribed.isEmpty })
    }

    @Test func streamFromTheHostFlowsUnderCredits() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        let (download, stream) = try await client.open(.download, Echo(text: ""))
        let sending = Task { try await host.stream(download.streamId, kibibytes: 300) }
        var received = 0
        for try await chunk in stream {
            received += chunk.bytes.count
            await stream.processed(chunk)
        }
        try await sending.value
        #expect(received == 300 * 1024)
        #expect(await eventually { await host.connection?.window.inFlight == 0 })
    }

    @Test func consumerThatStopsEarlyLetsTheNextStreamFlowPastAProbe() async throws {
        var hostConfiguration = FrameConnection.Configuration()
        // A probe soon after the stream stops: it waits for the flight to drain.
        hostConfiguration.window.rttSpan = .milliseconds(100)
        let host = TestHost()
        let client = HostClient(identity: Self.identity)
        try await reconnect(client, to: host, configuration: hostConfiguration)
        let (download, first) = try await client.open(.download, Echo(text: ""))
        let sending = Task { try await host.stream(download.streamId, kibibytes: 300) }
        // Never confirmed: the iteration's end gives up what the consumer held, though the handle stays.
        for try await _ in first { break }
        try await sending.value
        try await Task.sleep(for: .milliseconds(300))
        let (nextDownload, second) = try await client.open(.download, Echo(text: "6"))
        let next = Task { try await host.stream(nextDownload.streamId, kibibytes: 300) }
        var received = 0
        for try await chunk in second {
            received += chunk.bytes.count
            await second.processed(chunk)
        }
        try await next.value
        #expect(received == 300 * 1024)
        #expect(await eventually { await host.connection?.window.inFlight == 0 })
        withExtendedLifetime(first) {}
    }

    @Test func cancelledCallThatOpensAStreamDiscardsItsLateStream() async throws {
        var configuration = HostClient.Configuration()
        // Long enough that only the late answer can release the stream.
        configuration.connection.orphanTimeout = .seconds(600)
        let host = TestHost()
        let client = try await connected(to: host, configuration: configuration)
        let call = Task { try await client.call(.lateDownload, Echo(text: "")) }
        #expect(await eventually { await host.methods.contains("test.lateDownload") })
        call.cancel()
        await #expect(throws: HostError.cancelled) { try await call.value }
        await host.answerLateDownloads(stream: 9)
        try await host.stream(9, kibibytes: 300, end: false)
        #expect(await eventually { await host.connection?.window.inFlight == 0 })
    }

    @Test func changeFirstSentTooLongAgoFailsInsteadOfRepeating() async throws {
        var configuration = HostClient.Configuration()
        configuration.changeRetryLimit = .milliseconds(50)
        let host = TestHost()
        let client = try await connected(to: host, configuration: configuration)
        await host.setLosesChangeAnswers(true)
        let call = Task { try await client.call(.change, Echo(text: "commit")) }
        #expect(await eventually { await host.executions == 1 })
        await host.drop()
        await #expect(throws: HostError.outcomeUnknown) { try await call.value }
        #expect(await client.state == .disconnected)
        try await reconnect(client, to: host)
        #expect(await host.requestKeys.count == 1)
    }

    @Test func changeSentToAnEarlierRunOfTheHostFailsInsteadOfRepeating() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        await host.setLosesChangeAnswers(true)
        let call = Task { try await client.call(.change, Echo(text: "commit")) }
        #expect(await eventually { await host.executions == 1 })
        await host.drop()
        #expect(await eventually { await client.state == .disconnected })
        await host.restart()
        await host.setLosesChangeAnswers(false)
        try await reconnect(client, to: host)
        await #expect(throws: HostError.outcomeUnknown) { try await call.value }
        #expect(await host.executions == 1)
        #expect(await host.requestKeys.count == 1)
    }

    @Test func refusedSubscriptionEndsWithTheHostsError() async throws {
        let host = TestHost()
        await host.setSubscribeError(.versionMismatch)
        let client = try await connected(to: host)
        let deliveries = await client.events([.agents])
        await #expect(throws: HostError.versionMismatch) {
            for try await _ in deliveries {}
        }
        // A later subscription is a new one and goes through.
        await host.setSubscribeError(nil)
        var retried = await client.events([.agents]).makeAsyncIterator()
        guard case .snapshot? = try await retried.next() else {
            Issue.record("the retried subscription starts with no snapshot")
            return
        }
    }

    @Test func subscriptionAndUnsubscriptionGoOutInOrder() async throws {
        let host = TestHost()
        let client = try await connected(to: host)
        for _ in 0..<20 {
            let reader = Task {
                for try await _ in await client.events([.inbox]) {}
            }
            #expect(await eventually { await host.subscribed == [.inbox] })
            reader.cancel()
            #expect(await eventually { await host.subscribed.isEmpty })
        }
        var deliveries = await client.events([.inbox]).makeAsyncIterator()
        _ = try await deliveries.next()
        #expect(await host.subscribed == [.inbox])
    }

    @Test func refusedHandshakeLeavesTheClientDisconnected() async throws {
        let host = TestHost()
        await host.setRefusesClients(true)
        let client = HostClient(identity: Self.identity)
        await #expect(throws: HostError.unauthorized) { try await reconnect(client, to: host) }
        #expect(await client.state == .disconnected)
        await #expect(throws: HostError.offline) { try await client.call(.echo, Echo(text: "")) }
    }

    @Test func handshakeThatNeverAnswersIsOffline() async throws {
        var configuration = HostClient.Configuration()
        configuration.handshakeTimeout = .milliseconds(100)
        let client = HostClient(identity: Self.identity, configuration: configuration)
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        await #expect(throws: HostError.offline) { try await client.connect(over: clientEnd) }
        #expect(await client.state == .disconnected)
        withExtendedLifetime(hostEnd) {}
    }

    @Test func handshakeAnsweredAsItsTimeRunsOutKeepsItsConnection() async throws {
        let dropped = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<400 {
                group.addTask {
                    var configuration = HostClient.Configuration()
                    configuration.handshakeTimeout = .microseconds(index * 250)
                    guard let client = try? await connected(to: TestHost(), configuration: configuration)
                    else { return false }
                    try? await Task.sleep(for: .milliseconds(200))
                    return await client.state == .disconnected
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(dropped == 0)
    }

    @Test func silentHostEndsTheConnection() async throws {
        let host = TestHost()
        var configuration = HostClient.Configuration()
        configuration.connection.pingInterval = .milliseconds(20)
        configuration.connection.missedPingLimit = 3
        let client = try await connected(to: host, configuration: configuration)
        #expect(await eventually { await client.minRTT() != nil })
        // A host that stops reading answers no PING.
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        let connecting = Task { try await client.connect(over: clientEnd) }
        await #expect(throws: HostError.offline) { try await connecting.value }
        #expect(await client.state == .disconnected)
        withExtendedLifetime(hostEnd) {}
    }

    @Test func everyAnsweredHeartbeatTellsItsRoundTrip() async throws {
        let host = TestHost()
        var configuration = HostClient.Configuration()
        configuration.connection.pingInterval = .milliseconds(20)
        let client = try await connected(to: host, configuration: configuration)
        var roundTrips = client.roundTrips.makeAsyncIterator()
        // The heartbeat goes on: one round trip after another, each of this connection.
        for _ in 0..<3 {
            let roundTrip = try #require(await roundTrips.next())
            #expect(roundTrip >= .zero)
        }
    }

    @Test func brokenFrameFromTheHostEndsTheConnection() async throws {
        let client = HostClient(identity: Self.identity)
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        let connecting = Task { try await client.connect(over: clientEnd) }
        try hostEnd.send([0, 0, 0, 1, 0x7F])
        await #expect(throws: HostError.offline) { try await connecting.value }
        #expect(await client.state == .disconnected)
    }

    @Test func stateChangesAreReported() async throws {
        let host = TestHost()
        let client = HostClient(identity: Self.identity)
        var changes = client.stateChanges.makeAsyncIterator()
        try await reconnect(client, to: host)
        #expect(await changes.next() == .connecting)
        guard case .connected? = await changes.next() else {
            Issue.record("not connected")
            return
        }
        await client.disconnect()
        #expect(await changes.next() == .disconnected)
    }
}

/// How many times a follower of ``HostClient/connections()`` woke.
private actor Wakes {
    private(set) var count = 0

    func add() {
        count += 1
    }
}
