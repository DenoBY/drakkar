import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// The engine in this process: what is its own rather than every host's.
@Suite(.hangGuard)
struct HostEngineTests {
    @Test func engineForgetsAConnectionTheClientClosed() async throws {
        let host = InProcessHost()
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        #expect(await host.engine.connectionCount == 1)
        await client.disconnect()
        #expect(await eventually { await host.engine.connectionCount == 0 })
    }

    @Test func hostInsideTheAppNeitherHandsOverNorStops() async throws {
        let host = InProcessHost()
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        await #expect(throws: HostError.refused(.notADaemon)) {
            try await client.call(.handover, HandoverParams(build: "newer"))
        }
        await #expect(throws: HostError.refused(.notADaemon)) { try await client.call(.shutdown, Empty()) }
        #expect(await host.engine.connectionCount == 1)
        await client.disconnect()
    }

    @Test func clientThatAnswersIsDisconnectedAndLogged() async throws {
        let platform = RecordingPlatform()
        let host = InProcessHost(platform: platform)
        let connection = FrameConnection(transport: await host.connect(), role: .client)
        await connection.start()
        try connection.sendRPC(Array(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8))
        #expect(await connection.ended() == .transportClosed)
        #expect(await eventually { await host.engine.connectionCount == 0 })
        #expect(platform.errors.count == 1)
    }
}

@Suite("Watches of a host")
struct WatchesTests {
    @Test("An unwatch that comes before the watch's stream starts stops it; a stopped watch's end leaves a new one")
    func unwatchBeforeTheStream() async {
        let watches = Watches()
        let id = UUID()
        await watches.expect(id)
        await watches.stop(id)
        let work = Task<Void, Never> {}
        #expect(await watches.add(id, work) == false)

        let second = UUID()
        await watches.expect(second)
        let first = Task<Void, Never> { try? await Task.sleep(for: .seconds(3600)) }
        #expect(await watches.add(second, first))
        let next = Task<Void, Never> { try? await Task.sleep(for: .seconds(3600)) }
        await watches.stop(second)
        await watches.expect(second)
        #expect(await watches.add(second, next))
        await watches.remove(second, first)
        await watches.stop(second)
        #expect(next.isCancelled)
        #expect(first.isCancelled)
    }
}
