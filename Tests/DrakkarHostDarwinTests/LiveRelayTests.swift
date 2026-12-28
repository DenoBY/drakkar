import DrakkarHost
import DrakkarLink
import DrakkarLinkDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostDarwin

/// A device and an engine over the real relay, in a room of keys made for the run, which it closes for good.
///
/// Off unless asked: `DRAKKAR_LIVE_RELAY=1 swift test --filter LiveRelay`. The engine goes through a proxy of the test's
/// own, which cuts its network, and through the one of `HTTPS_PROXY` when there is one.
@Suite(
    "Live relay",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_RELAY"] != nil),
    HangGuard(looks: 900)
)
struct LiveRelayTests {
    private struct Stand {
        let device: DeviceStand
        let pairs: FakeDevicePairs
        let engine: HostEngine
        let network = AsyncStream.makeStream(of: Void.self)

        init(through proxy: AgentProxy) throws {
            device = try DeviceStand("live")
            pairs = FakeDevicePairs([device.pair])
            let missing = FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)")
            engine = HostEngine.userMacForTests(
                identity: HostEngine.Identity(hostId: HostID(rawValue: "live"), build: "live"),
                platform: DarwinPlatform(
                    processes: TestProcesses(),
                    trash: { _ in throw CocoaError(.featureUnsupported) },
                    sleepHold: RecordingSleepHold(),
                    networkChanges: { [network] in network.stream },
                    removesWhatTrashRefuses: true
                ),
                storage: .inMemory,
                adapters: AgentUnderTest.claude.adapters(
                    claude: ClaudeFolders(root: missing),
                    registry: AgentRegistry([])
                ),
                devices: DeviceParts(pairs: pairs, proxy: { proxy }),
                seams: HostEngine.TestSeams(liveSessions: { AsyncStream { _ in } })
            )
        }

        func isEntered(_ times: Int) async -> Bool {
            await eventually(looks: 60_000) {
                pairs.news.count { if case .entered = $0 { true } else { false } } >= times
            }
        }

        func connectPhone() async throws -> PhoneRelayConnection {
            let socket = try await URLSessionRelaySocket.open(.drakkar, room: .pair(device.pair.room))
            return await device.phone(over: socket, address: RelayAddress.drakkar.host)
        }

        func call(on phone: PhoneRelayConnection) async throws -> HostClient {
            let client = DeviceStand.client()
            try await client.connect(over: try await device.openChannel(on: phone))
            _ = try await HostPower(client: client).status()
            return client
        }

        /// Takes the engine's place at the relay, so the engine's own connection ends with `replaced`.
        func remove() async throws {
            let machine = MachineRelayConnection(
                socket: try await URLSessionRelaySocket.open(.drakkar, room: .pair(device.pair.room)),
                address: RelayAddress.drakkar.host,
                room: device.pair.room,
                identity: device.pair.identity,
                as: device.pair.machine,
                peer: device.pair.peer
            )
            await machine.start()
            await machine.ask(try .remove(device.keys, owner: device.owner, cryptography: SwiftCryptography()))
            #expect(await machine.ended() == .refused(.closed))
        }

        var welcome: RelayWelcome? {
            pairs.news.lazy.compactMap { if case .entered(let welcome) = $0 { welcome } else { nil } }.first
        }

        var closure: PairClosure? {
            pairs.news.lazy.compactMap { if case .closed(let closure) = $0 { closure } else { nil } }.first
        }
    }

    private func withStand(through proxy: AgentProxy, _ body: (Stand) async throws -> Void) async throws {
        let stand = try Stand(through: proxy)
        var failure: (any Error)?
        do { try await body(stand) } catch { failure = error }
        try await Task { try await stand.remove() }.value
        await stand.engine.stop()
        if let failure { throw failure }
    }

    private func tell(_ what: String, since start: ContinuousClock.Instant) {
        FileHandle.standardError.write(Data("live relay: \(what) \(ContinuousClock.now - start)\n".utf8))
    }

    @Test func deviceReturnsAfterACutNetworkAndNotOnceItsPairIsRemoved() async throws {
        let proxy = try LocalProxy()
        try await withStand(through: AgentProxy(address: "http://127.0.0.1:\(proxy.port)")) { stand in
            var start = ContinuousClock.now
            #expect(await stand.isEntered(1))
            tell("the engine is let in after", since: start)
            start = .now
            let phone = try await stand.connectPhone()
            let client = try await stand.call(on: phone)
            tell("the device got its first answer after", since: start)

            proxy.cut()
            stand.network.continuation.yield()
            start = .now
            #expect(await eventually(looks: 60_000) { await stand.engine.connectionCount == 0 })
            tell("the engine noticed the cut network after", since: start)
            proxy.mend()
            start = .now
            #expect(await stand.isEntered(2))
            tell("the engine is back after", since: start)

            // The relay does not tell the device that the engine came back: its next message learns it.
            let asking = Task { try await HostPower(client: client).status() }
            #expect(await eventually(looks: 60_000) { await client.state == .disconnected })
            asking.cancel()
            _ = try await stand.call(on: phone)
            #expect(stand.welcome?.created == true)

            try await stand.remove()
            #expect(await phone.ended() == .refused(.closed))
            #expect(
                await eventually(looks: 60_000) {
                    stand.network.continuation.yield()
                    try await Task.sleep(for: .seconds(1))
                    return stand.closure != nil
                }
            )
            let closure = try #require(stand.closure)
            #expect(
                closure.isGenuine(
                    room: stand.device.pair.room,
                    phone: stand.device.keys.phone,
                    owner: stand.device.keys.owner,
                    cryptography: SwiftCryptography()
                )
            )
            let again = try await stand.connectPhone()
            #expect(await again.ended() == .refused(.closed))
        }
    }

    @Test(.enabled(if: AgentProxy.inEnvironment(ProcessInfo.processInfo.environment) != nil))
    func engineGoesThroughTheProxyOfTheUser() async throws {
        let proxy = AgentProxy.inEnvironment(ProcessInfo.processInfo.environment)
        try await withStand(through: try #require(proxy)) { stand in
            let start = ContinuousClock.now
            #expect(await stand.isEntered(1))
            tell("through the user's proxy the engine is let in after", since: start)
            let phone = try await stand.connectPhone()
            _ = try await stand.call(on: phone)
            tell("and answered the device after", since: start)
            try await stand.remove()
            #expect(await phone.ended() == .refused(.closed))
        }
    }
}
