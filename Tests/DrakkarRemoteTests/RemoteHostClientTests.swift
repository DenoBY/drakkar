import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import Foundation
import Testing

/// A host in memory that answers the handshake: what `RemoteHostClient` needs to see a machine online.
actor MemoryHost {
    let hostId = HostID(rawValue: "server-1")
    let runId = UUID()
    private(set) var connection: FrameConnection?
    private(set) var handshakes = 0
    var refuses = false

    func setRefuses(_ refuses: Bool) {
        self.refuses = refuses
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
        let reply: [UInt8]?
        if method == RPCMethod.initialize.name, !refuses {
            handshakes += 1
            let result = InitializeResult(
                hostId: hostId,
                build: "100",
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
    private(set) var closed = false

    init(host: MemoryHost) {
        self.host = host
    }

    func fail(_ failures: SSHFailure...) {
        self.failures += failures
    }

    func endWith(_ failure: SSHFailure?) {
        endings.append(failure)
    }

    func open() async throws(SSHFailure) -> any HostTransport {
        opens += 1
        if !failures.isEmpty { throw failures.removeFirst() }
        let (client, hostEnd) = InMemoryTransport.pair()
        await host.accept(hostEnd)
        return client
    }

    func ended(_ transport: any HostTransport) async -> SSHFailure? {
        endings.isEmpty ? nil : endings.removeFirst()
    }

    func close() async {
        closed = true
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

    func remote(backoff: Backoff = Backoff(first: .milliseconds(10)), offlineAfter: Duration = .seconds(600))
        -> RemoteHostClient
    {
        var configuration = RemoteHostClient.Configuration()
        configuration.backoff = backoff
        configuration.offlineAfter = offlineAfter
        let client = HostClient(
            identity: HostClient.Identity(
                build: "100",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        return RemoteHostClient(client: client, link: link, systemEvents: events, configuration: configuration)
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
        #expect(result.hostId == host.hostId)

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
        // Wake does not bring a password prompt back on its own.
        events.send(.didWake)
        #expect(await link.opens == 1)

        await remote.reconnectNow()
        #expect(await eventually { await isOnline(remote) })
        #expect(await link.opens == 2)
        await remote.stop()
    }

    @Test func refusedHandshakeNeedsTheUser() async throws {
        await host.setRefuses(true)
        let remote = remote()
        await remote.start()
        #expect(await eventually { await remote.status == .needsAttention(.refused(.unauthorized)) })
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
}
