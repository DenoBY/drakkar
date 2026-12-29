import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarRemote

/// A host in memory that answers the handshake: what `RemoteHostClient` needs to see a machine online.
actor MemoryHost {
    private(set) var hostId = HostID(rawValue: "server-1")
    /// The build the handshake reports.
    private(set) var build = "100"
    let runId = UUID()
    private(set) var connection: FrameConnection?
    private(set) var handshakes = 0
    var refuses = false
    /// No `drakkar-host` there: the handshake gets no answer and the channel ends.
    var absent = false

    func setBuild(_ build: String) {
        self.build = build
    }

    func setRefuses(_ refuses: Bool) {
        self.refuses = refuses
    }

    func setAbsent(_ absent: Bool) {
        self.absent = absent
    }

    func setHostId(_ hostId: HostID) {
        self.hostId = hostId
    }

    func accept(_ transport: any HostTransport) async {
        let connection = FrameConnection(transport: transport, role: .host, configuration: .inMemory)
        self.connection = connection
        await connection.start()
        Task {
            for await message in connection.rpcMessages {
                self.answer(message, on: connection)
            }
        }
    }

    /// Drops the connection, as a host that went away.
    func drop() async {
        await connection?.close()
        connection = nil
    }

    private func answer(_ message: [UInt8], on connection: FrameConnection) {
        guard case .request(let id, let method) = try? RPCEnvelope(json: message) else { return }
        if absent {
            Task { await connection.close() }
            return
        }
        let reply: [UInt8]?
        if method == RPCMethod.initialize.name, !refuses {
            handshakes += 1
            let result = InitializeResult(
                hostId: hostId,
                build: build,
                protocolVersion: ProtocolVersion.current,
                capabilities: [],
                os: "linux",
                arch: "x86_64",
                hostTime: Timestamp(rawValue: 0),
                runId: runId
            )
            reply = try? RPCCoding.encode(RPCSuccess(id: id, result: result))
        } else {
            reply = try? RPCCoding.encode(RPCFailure(id: id, error: RPCErrorObject(.unauthorized)))
        }
        if let reply { try? connection.sendRPC(reply) }
    }
}

/// A link whose opens go to a `MemoryHost` or fail as planned.
actor FakeLink: RemoteLink {
    let host: MemoryHost
    /// Failures of the next opens, in order; an open without one reaches the host.
    private var failures: [SSHFailure] = []
    /// What `ended` reports for the next ended transport.
    private var endings: [SSHFailure?] = []
    private(set) var opens = 0
    /// How many times the link was asked why a transport ended.
    private(set) var endsAsked = 0
    /// Whether each open could ask the user, in order.
    private(set) var interactive: [Bool] = []
    private(set) var closed = false
    private(set) var controlsGivenUp = 0
    private(set) var lastLooks = 0
    /// Signing in needs a prompt: an open that may not ask fails with `signInNeeded`.
    var asks = false
    var healthy = true
    /// Opens wait here until `release()`.
    private var gate: [CheckedContinuation<Void, Never>]?
    /// The transports opened so far, for `cut()`.
    private var opened: [CuttableTransport] = []

    func setAsks(_ asks: Bool) {
        self.asks = asks
    }

    func setHealthy(_ healthy: Bool) {
        self.healthy = healthy
    }

    /// Makes the next opens wait until `release()`.
    func hold() {
        gate = gate ?? []
    }

    /// Lets the waiting opens go on.
    func release() {
        let waiting = gate ?? []
        gate = nil
        for open in waiting {
            open.resume()
        }
    }

    var waitingOpens: Int { gate?.count ?? 0 }

    /// Makes what the transports opened so far send vanish, as over a network gone while the Mac slept; the link
    /// itself still looks up.
    func cut() {
        for transport in opened { transport.cut() }
    }

    func loseNextSend() {
        for transport in opened { transport.loseNextSend() }
    }

    init(host: MemoryHost) {
        self.host = host
    }

    func fail(_ failures: SSHFailure...) {
        self.failures += failures
    }

    func endWith(_ failure: SSHFailure?) {
        endings.append(failure)
    }

    func open(interactive: Bool) async throws(SSHFailure) -> any HostTransport {
        opens += 1
        self.interactive.append(interactive)
        if gate != nil { await withCheckedContinuation { gate?.append($0) } }
        if !failures.isEmpty { throw failures.removeFirst() }
        if asks, !interactive { throw .signInNeeded }
        let (client, hostEnd) = InMemoryTransport.pair()
        await host.accept(hostEnd)
        let transport = CuttableTransport(client)
        opened.append(transport)
        return transport
    }

    func ended(_ transport: any HostTransport) async -> SSHFailure? {
        endsAsked += 1
        return endings.isEmpty ? nil : endings.removeFirst()
    }

    func isHealthy() async -> Bool {
        healthy
    }

    func giveUpSilentControl(unless answers: @Sendable () async -> Bool) async -> Bool {
        lastLooks += 1
        if await answers() { return true }
        controlsGivenUp += 1
        for transport in opened { await transport.close() }
        return false
    }

    func close() async {
        closed = true
    }
}

/// A transport in memory whose sends vanish once cut.
final class CuttableTransport: HostTransport {
    private let inner: InMemoryTransport
    private let sendsToLose = Mutex(0)

    init(_ inner: InMemoryTransport) {
        self.inner = inner
    }

    var incoming: AsyncStream<[UInt8]> { inner.incoming }

    func cut() {
        sendsToLose.withLock { $0 = .max }
    }

    func loseNextSend() {
        sendsToLose.withLock { $0 = 1 }
    }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        let isLost = sendsToLose.withLock { left in
            defer { left = max(0, left - 1) }
            return left > 0
        }
        guard !isLost else { return }
        try inner.send(bytes)
    }

    func close() async {
        inner.close()
    }
}

/// Wake and network changes a test sends itself.
final class TestSystemEvents: SystemEventSource {
    private let stream: AsyncStream<SystemEvent>
    private let continuation: AsyncStream<SystemEvent>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream(of: SystemEvent.self)
    }

    func events() -> AsyncStream<SystemEvent> {
        stream
    }

    func send(_ event: SystemEvent) {
        continuation.yield(event)
    }
}

@Suite(.hangGuard)
struct RemoteHostClientTests {
    let host = MemoryHost()
    let link: FakeLink
    let events = TestSystemEvents()

    init() {
        link = FakeLink(host: host)
    }

    func remote(
        backoff: Backoff = Backoff(first: .milliseconds(10)),
        offlineAfter: Duration = .seconds(600),
        probeLimit: Duration = .seconds(3),
        secondProbeLimit: Duration = .seconds(2),
        heartbeat: Bool = true,
        expectedHost: HostID? = nil
    ) -> RemoteHostClient {
        var configuration = RemoteHostClient.Configuration()
        configuration.backoff = backoff
        configuration.offlineAfter = offlineAfter
        configuration.probeLimit = probeLimit
        configuration.secondProbeLimit = secondProbeLimit
        var clientConfiguration = HostClient.Configuration()
        if !heartbeat { clientConfiguration.connection = .inMemory }
        let client = HostClient(
            identity: HostClient.Identity(
                build: "100",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            ),
            configuration: clientConfiguration
        )
        return RemoteHostClient(
            client: client,
            expectedHost: expectedHost,
            link: link,
            systemEvents: events,
            configuration: configuration
        )
    }

    func isOnline(_ remote: RemoteHostClient) async -> Bool {
        if case .online = await remote.status { return true }
        return false
    }

    @Test func connectsAndReconnectsAfterADrop() async throws {
        let remote = remote()
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        guard case .online(let result) = await statuses.next() else {
            Issue.record("not online")
            return
        }
        #expect(await result.hostId == host.hostId)

        await host.drop()
        guard case .reconnecting = await statuses.next() else {
            Issue.record("not reconnecting")
            return
        }
        guard case .online = await statuses.next() else {
            Issue.record("not online again")
            return
        }
        #expect(await host.handshakes == 2)
        await remote.stop()
        #expect(await link.closed)
        #expect(await remote.status == .stopped)
    }

    @Test func severalReadersFollowTheStatusFromWhatItIsNowToTheStop() async throws {
        let remote = remote()
        let readers = [await remote.statuses(), await remote.statuses()].map { statuses in
            Task {
                var seen: [String] = []
                for await status in statuses {
                    if case .online = status { seen.append("online") } else { seen.append("\(status)") }
                }
                return seen
            }
        }
        await remote.start()
        #expect(await eventually { await isOnline(remote) })
        await remote.stop()
        for reader in readers {
            let seen = await reader.value
            #expect(seen == ["stopped", "connecting", "online", "stopped"])
        }
        var late = await remote.statuses().makeAsyncIterator()
        #expect(await late.next() == .stopped)
        #expect(await late.next() == nil)
    }

    @Test func unreachableMachineRetriesWithBackoffAndTurnsOffline() async throws {
        await link.fail(.unreachable("Connection refused"), .unreachable("Connection refused"))
        let remote = remote(offlineAfter: .zero)
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        guard case .offline = await statuses.next() else {
            Issue.record("not offline")
            return
        }
        guard case .online = await statuses.next() else {
            Issue.record("not online")
            return
        }
        #expect(await link.opens == 3)
        await remote.stop()
    }

    @Test func failureOnlyTheUserCanFixWaitsForReconnect() async throws {
        await link.fail(.authenticationFailed)
        let remote = remote()
        await remote.start()
        #expect(await eventually { await remote.status == .needsAttention(.ssh(.authenticationFailed)) })
        events.send(.didWake)
        #expect(await link.opens == 1)

        await remote.reconnectNow()
        #expect(await eventually { await isOnline(remote) })
        #expect(await link.opens == 2)
        await remote.stop()
    }

    @Test func tryingAgainTellsTheEndOfItsAttemptEvenWhenTheStatusStaysOffline() async throws {
        await link.fail(.unreachable("Connection refused"), .unreachable("Connection refused"))
        // Offline at the first failure, and no attempt of its own for an hour: only the user's.
        let remote = remote(backoff: Backoff(first: .seconds(3600), longest: .seconds(3600)), offlineAfter: .zero)
        await remote.start()
        #expect(await eventually { if case .offline = await remote.status { true } else { false } })
        let offline = await remote.status
        #expect(await remote.attemptNow() == false)
        #expect(await link.opens == 2)
        #expect(await remote.status == offline)
        #expect(await remote.attemptNow())
        #expect(await isOnline(remote))
        #expect(await remote.attemptNow())
        await remote.stop()
        #expect(await remote.attemptNow() == false)
    }

    @Test func tryingAgainDuringAnAutomaticAttemptThatConnectsEndsOnline() async throws {
        await link.fail(.unreachable("Network is unreachable"))
        let remote = remote(backoff: Backoff(first: .seconds(3600), longest: .seconds(3600)))
        await remote.start()
        #expect(await eventually { if case .reconnecting = await remote.status { true } else { false } })
        await link.hold()
        events.send(.didWake)
        #expect(await eventually { await link.waitingOpens == 1 })
        let tried = Task { await remote.attemptNow() }
        #expect(await eventually { await remote.hasMissedKick })
        await link.release()
        #expect(await tried.value)
        #expect(await isOnline(remote))
        #expect(await !remote.hasMissedKick)
        await remote.stop()
    }

    @Test func refusedHandshakeNeedsTheUser() async throws {
        await host.setRefuses(true)
        let remote = remote()
        await remote.start()
        #expect(await eventually { await remote.status == .needsAttention(.refused(.unauthorized)) })
        await remote.stop()
    }

    @Test func refusedHandshakeIsNotTakenForAChannelThatTimedOut() async throws {
        await host.setRefuses(true)
        let remote = remote()
        await remote.start()
        #expect(await eventually { await remote.status == .needsAttention(.refused(.unauthorized)) })
        // The link would take the channel the client closed after the refusal for one that timed out.
        #expect(await link.endsAsked == 0)
        await remote.stop()
    }

    @Test func wakeSkipsTheBackoff() async throws {
        await link.fail(.unreachable("Network is unreachable"))
        let remote = remote(backoff: Backoff(first: .seconds(3600), longest: .seconds(3600)))
        await remote.start()
        #expect(await eventually { if case .reconnecting = await remote.status { true } else { false } })
        events.send(.didWake)
        #expect(await eventually { await isOnline(remote) })
        await remote.stop()
    }

    @Test func endedChannelWithAFailureTheUserFixesStops() async throws {
        let remote = remote()
        await remote.start()
        #expect(await eventually { await isOnline(remote) })
        await link.endWith(.hostKeyChanged)
        await host.drop()
        #expect(await eventually { await remote.status == .needsAttention(.ssh(.hostKeyChanged)) })
        #expect(await link.opens == 1)
        await remote.stop()
    }

    @Test func callsFailOfflineAfterStop() async throws {
        let remote = remote()
        await remote.start()
        #expect(await eventually { await isOnline(remote) })
        await remote.stop()
        await #expect(throws: HostError.offline) {
            try await remote.client.call(.eventsUnsubscribe, EventsUnsubscribeParams(topics: []))
        }
    }

    @Test func onlyTheUsersConnectsMayAsk() async throws {
        let remote = remote()
        await remote.start()
        #expect(await eventually { await isOnline(remote) })
        // A password sign-in: the automatic reconnect after a drop does not bring the window up.
        await link.setAsks(true)
        await host.drop()
        #expect(await eventually { await remote.status == .needsAttention(.ssh(.signInNeeded)) })
        await remote.reconnectNow()
        #expect(await eventually { await isOnline(remote) })
        #expect(await link.interactive == [true, false, true])
        await remote.stop()
    }

    @Test func wakeDuringAnAttemptSkipsTheNextPause() async throws {
        await link.fail(.unreachable("Network is unreachable"))
        await link.hold()
        let remote = remote(backoff: Backoff(first: .seconds(3600), longest: .seconds(3600)))
        await remote.start()
        #expect(await eventually { await link.waitingOpens == 1 })
        events.send(.didWake)
        // The wake reaches the client while the attempt still runs.
        #expect(await eventually { await remote.hasMissedKick })
        await link.release()
        #expect(await eventually { await isOnline(remote) })
        #expect(await link.opens == 2)
        await remote.stop()
    }

    @Test func wakeChecksAnOnlineConnection() async throws {
        let remote = remote(backoff: Backoff(first: .seconds(3600), longest: .seconds(3600)))
        await remote.start()
        #expect(await eventually { await isOnline(remote) })
        await link.setHealthy(false)
        events.send(.networkChanged)
        #expect(await eventually { await link.opens == 2 })
        #expect(await eventually { await isOnline(remote) })
        await remote.stop()
    }

    @Test func wakeDropsAConnectionWhoseHostNoLongerAnswersThoughTheLinkLooksUp() async throws {
        // No heartbeat: only the check after the wake can tell.
        let remote = remote(
            backoff: Backoff(first: .seconds(3600), longest: .seconds(3600)),
            probeLimit: .seconds(1),
            heartbeat: false
        )
        await remote.start()
        #expect(await eventually { await isOnline(remote) })
        await link.cut()
        events.send(.didWake)
        #expect(await eventually { await link.opens == 2 })
        #expect(await link.controlsGivenUp == 1)
        #expect(await eventually { await isOnline(remote) })
        #expect(await remote.tries == RemoteHostClient.Tries())
        await remote.stop()
    }

    @Test func slowHostThatAnswersTheSecondLookKeepsItsConnection() async throws {
        let remote = remote(probeLimit: .seconds(1), secondProbeLimit: .seconds(600), heartbeat: false)
        await remote.start()
        #expect(await eventually { await isOnline(remote) })
        await link.loseNextSend()
        events.send(.networkChanged)
        #expect(await eventually { await link.lastLooks == 1 })
        #expect(await eventually { await !remote.probing })
        #expect(await link.opens == 1)
        #expect(await link.controlsGivenUp == 0)
        #expect(await isOnline(remote))
        await remote.stop()
    }

    @Test func anotherHostIsNeverOnline() async throws {
        await host.setHostId(HostID(rawValue: "someone-else"))
        let remote = remote(expectedHost: HostID(rawValue: "server-1"))
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        let another = RemoteHostClient.AnotherHost(id: HostID(rawValue: "someone-else"), build: "100")
        #expect(await statuses.next() == .needsAttention(.wrongHost(another)))
        #expect(await remote.client.state == .disconnected)
        await remote.stop()
    }

    @Test func aHostTheUserTakesComesOnlineButNotAnotherOne() async throws {
        let reinstalled = HostID(rawValue: "someone-else")
        await host.setHostId(reinstalled)
        let remote = remote(expectedHost: HostID(rawValue: "server-1"))
        await remote.start()
        let another = RemoteHostClient.AnotherHost(id: reinstalled, build: "100")
        #expect(await eventually { await remote.status == .needsAttention(.wrongHost(another)) })
        // Only the host that answered: one the user did not see is not taken.
        #expect(await !remote.takeHost(HostID(rawValue: "third")))
        #expect(await remote.takeHost(reinstalled))
        await remote.reconnectNow()
        #expect(await eventually { await isOnline(remote) })
        #expect(await !remote.takeHost(reinstalled))
        await remote.stop()
    }

    @Test func triesTellWhyTheLastAttemptFailedWhenTheNextStartsAndThatTheUsersRuns() async throws {
        let timedOut = SSHFailure.unreachable("ssh: connect to host 203.0.113.148 port 22: Operation timed out")
        await link.fail(timedOut)
        let remote = remote(backoff: Backoff(first: .seconds(3600), longest: .seconds(3600)), offlineAfter: .zero)
        await remote.start()
        #expect(await eventually { await remote.tries.nextAt != nil })
        let tries = await remote.tries
        #expect(tries.failure == timedOut)
        #expect(tries.failedAt != nil)
        #expect(tries.attempt == nil)
        #expect((tries.nextAt ?? .distantPast) > Date().addingTimeInterval(3000))
        await link.hold()
        await remote.reconnectNow()
        #expect(await eventually { await link.waitingOpens == 1 })
        #expect(await remote.tries.attempt == .user)
        #expect(await remote.tries.nextAt == nil)
        await link.release()
        #expect(await eventually { await isOnline(remote) })
        #expect(await remote.tries == RemoteHostClient.Tries())
        await remote.stop()
    }

    @Test func anAutomaticAttemptBecomesTheUsersWhenTheyAskDuringIt() async throws {
        await link.fail(.unreachable("Connection refused"))
        let remote = remote(backoff: Backoff(first: .seconds(3600), longest: .seconds(3600)), offlineAfter: .zero)
        await remote.start()
        #expect(await eventually { await remote.tries.nextAt != nil })
        await link.hold()
        events.send(.didWake)
        #expect(await eventually { await link.waitingOpens == 1 })
        #expect(await remote.tries.attempt == .automatic)
        #expect(await remote.tries.failure == .unreachable("Connection refused"))
        await remote.reconnectNow()
        #expect(await remote.tries.attempt == .user)
        await link.release()
        #expect(await eventually { await isOnline(remote) })
        await remote.stop()
    }

    @Test func aRejectedKeyHasNoNextAttempt() async throws {
        await link.fail(.authenticationFailed)
        let remote = remote()
        await remote.start()
        #expect(await eventually { await remote.status == .needsAttention(.ssh(.authenticationFailed)) })
        let tries = await remote.tries
        #expect(tries.failure == .authenticationFailed)
        #expect(tries.nextAt == nil)
        #expect(tries.attempt == nil)
        await remote.stop()
    }
}
