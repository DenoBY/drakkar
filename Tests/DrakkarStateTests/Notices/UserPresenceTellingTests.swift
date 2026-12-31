import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

@MainActor
@Suite("Hosts hear that the user is at this Mac", .hangGuard)
struct UserPresenceTellingTests {
    private final class Touches {
        var last: ContinuousClock.Instant

        init(_ last: ContinuousClock.Instant) {
            self.last = last
        }
    }

    private struct Stand {
        let clock = HandClock()
        let touches: Touches
        let telling: UserPresenceTelling
        let engine: HostEngine
        let client = Self.newClient()

        static func newClient() -> HostClient {
            HostClient(
                identity: HostClient.Identity(
                    build: "test",
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                )
            )
        }

        @MainActor
        init() async {
            let clock = clock
            let touches = Touches(clock.now)
            self.touches = touches
            var links = DeviceLinkSeams()
            links.now = { clock.now }
            let missing = FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)")
            engine = HostEngine.serverForTests(
                identity: HostEngine.Identity(hostId: HostID(rawValue: "server"), build: "test"),
                platform: DarwinPlatform(processes: TestProcesses(), trash: { _ in }),
                storage: .inMemory,
                adapters: AgentUnderTest.claude.adapters(
                    claude: ClaudeFolders(root: missing),
                    registry: AgentRegistry([])
                ),
                seams: HostEngine.TestSeams(liveSessions: { AsyncStream { _ in } }, devices: links)
            )
            telling = UserPresenceTelling(
                now: { clock.now },
                sleep: { try await clock.sleep(for: $0) },
                sinceLastInput: { clock.now - touches.last }
            )
            telling.follow([HostID(rawValue: "server"): client])
            #expect(await eventually { clock.sleeping == 1 })
        }

        func connect() async throws {
            try await client.connect(over: await engine.connectInMemory(as: .socket))
        }

        var heard: ContinuousClock.Instant? {
            get async { await engine.isolated { $0.pushes.desk.userSeenAt } }
        }

        @MainActor
        func look() async {
            clock.advance(by: UserPresenceTelling.lookInterval)
            #expect(await eventually { clock.sleeping == 1 })
        }

        @MainActor
        func touch() -> ContinuousClock.Instant {
            touches.last = clock.now
            return clock.now
        }
    }

    @Test("At once on a connection, and within a minute of a touch")
    func told() async throws {
        let stand = await Stand()
        let first = stand.touch()
        await stand.look()
        try await stand.connect()
        #expect(await eventually { await stand.heard == first })

        for _ in 0..<4 {
            _ = stand.touch()
            await stand.look()
            #expect(
                await eventually {
                    guard let heard = await stand.heard else { return false }
                    return stand.clock.now - heard <= .seconds(60)
                }
            )
        }
        let last = try #require(await stand.heard)
        #expect(last > first)

        for _ in 0..<20 { await stand.look() }
        let before = try #require(await stand.heard)
        let back = stand.touch()
        await stand.look()
        #expect(await eventually { await stand.heard == back })
        #expect(back > before)
    }

    @Test("With no machine left to tell nothing is looked at")
    func nobodyToTell() async {
        let stand = await Stand()
        stand.telling.follow([:])
        #expect(await eventually { stand.clock.sleeping == 0 })
        stand.telling.follow([HostID(rawValue: "server"): stand.client])
        #expect(await eventually { stand.clock.sleeping == 1 })
    }

    @Test("This Mac's own host is told only while a device is paired")
    func onlyForDevices() async throws {
        let harness = Harness()
        _ = await harness.open()
        let presence = harness.store.appNotices.hostNotices.presence
        let mac = harness.store.services.thisMacId
        #expect(presence.hosts == [mac])
        #expect(await harness.tell([]))
        #expect(await eventually { presence.hosts.isEmpty })
        #expect(await harness.tell([.iPhone]))
        #expect(await eventually { presence.hosts == [mac] })
    }

    @Test("A server that does not answer keeps the word from nobody else")
    func silentServer() async throws {
        let stand = await Stand()
        let silent = HostWithoutAnswers()
        let clients = (0..<4).map { _ in Stand.newClient() }
        var hosts = [HostID(rawValue: "server"): stand.client]
        for (index, client) in clients.enumerated() { hosts[HostID(rawValue: "silent-\(index)")] = client }
        stand.telling.follow(hosts)
        try await stand.connect()
        for client in clients { try await client.connect(over: await silent.connect()) }
        #expect(await eventually { await silent.callCount == clients.count })
        #expect(await eventually { await stand.heard == stand.touches.last })

        stand.clock.advance(by: .seconds(60))
        let touched = stand.touch()
        await stand.look()
        #expect(await eventually { await stand.heard == touched })
    }
}

private actor HostWithoutAnswers {
    private var connections: [FrameConnection] = []
    private(set) var callCount = 0

    func connect() async -> any HostTransport {
        let (client, host) = InMemoryTransport.pair()
        let connection = FrameConnection(transport: host, role: .host)
        connections.append(connection)
        await connection.start()
        Task {
            for await message in connection.rpcMessages { self.take(message, on: connection) }
        }
        return client
    }

    private func take(_ message: [UInt8], on connection: FrameConnection) {
        guard case .request(let id, let method) = try? RPCEnvelope(json: message) else { return }
        guard method == RPCMethod.initialize.name else {
            callCount += 1
            return
        }
        let result = InitializeResult(
            hostId: HostID(rawValue: "silent"),
            build: "test",
            protocolVersion: ProtocolVersion.current,
            capabilities: [.push],
            os: "linux",
            arch: "aarch64",
            hostTime: Timestamp(rawValue: 0),
            runId: UUID()
        )
        try? connection.sendRPC(RPCCoding.encode(RPCSuccess(id: id, result: result)))
    }
}
