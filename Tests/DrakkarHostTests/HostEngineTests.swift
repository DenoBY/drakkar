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
