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
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )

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
            let behind = stand.clock.now - (try #require(await stand.heard))
            #expect(behind <= .seconds(60))
        }
        let last = try #require(await stand.heard)
        #expect(last > first)

        for _ in 0..<20 { await stand.look() }
        let before = try #require(await stand.heard)
        let back = stand.touch()
        await stand.look()
        #expect(await stand.heard == back && back > before)
    }
}
