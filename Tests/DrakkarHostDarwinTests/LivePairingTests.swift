import DrakkarHost
import DrakkarLink
import DrakkarLinkDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostDarwin

/// A device paired and removed over the real relay, with keys made for the run; it leaves its room closed and its code
/// burned.
///
/// Off unless asked: `DRAKKAR_LIVE_RELAY=1 swift test --filter LivePairing`.
@Suite(
    "Live pairing",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_RELAY"] != nil),
    HangGuard(looks: 900)
)
struct LivePairingTests {
    @Test func deviceIsPairedCallsAndIsRemoved() async throws {
        let engine = Self.engine()
        let window = DeviceStand.client()
        try await window.connect(over: await engine.connectInMemory())
        var paired: String?
        var failure: (any Error)?
        do { try await pair(window, &paired) } catch { failure = error }
        if let paired { _ = try? await Self.call(.remove(device: paired), on: window) as DevicesState }
        let state: DevicesState = try await Self.call(.cancel, on: window)
        #expect(state.devices.isEmpty)
        #expect(
            await eventually(looks: 4000) {
                try await (Self.call(.list, on: window) as DevicesState).leaving.isEmpty
            }
        )
        await engine.stop()
        if let failure { throw failure }
    }

    private func pair(_ window: HostClient, _ paired: inout String?) async throws {
        let dial: PhoneStandIn.Dial = { try await URLSessionRelaySocket.open(.drakkar, room: $0) }
        let phone = try PhoneStandIn(address: RelayAddress.drakkar.host, dial: dial)
        var start = ContinuousClock.now
        let link = (try await Self.call(.begin, on: window) as DeviceCode).link.revealed
        tell("the code is shown after", since: start)
        start = .now
        async let answer = phone.pair(with: link)
        let request = try #require(
            await eventuallyRead(looks: 4000) { () -> UUID? in
                guard
                    case .asking(let request, phone.code, _, _, _) =
                        try await (Self.call(.list, on: window) as DevicesState).pairing
                else { return nil }
                return request
            }
        )
        tell("both show the code after", since: start)
        let second = try PhoneStandIn(address: RelayAddress.drakkar.host, dial: dial)
        #expect(try await second.pair(with: link) == .failure(.usedByAnother))

        start = .now
        let state: DevicesState = try await Self.call(.connect(request: request), on: window)
        paired = state.devices.first?.id
        let mac = try await answer.get()
        tell("the device has its answer after", since: start)
        // The Mac burned the code once the device kept the answer.
        #expect(try await second.pair(with: link) == .failure(.usedByAnother))

        start = .now
        let connection = try await phone.enter(mac)
        let client = try await phone.call(mac, link, on: connection)
        _ = try await HostPower(client: client).status()
        tell("the device got its first answer after", since: start)

        start = .now
        let _: DevicesState = try await Self.call(.remove(device: try #require(paired)), on: window)
        #expect(await connection.ended() == .refused(.closed))
        tell("the removed device is cut off after", since: start)
        #expect(try await phone.enter(mac).ended() == .refused(.closed))
    }

    private static func call<Answer: Codable & Sendable>(
        _ call: DeviceCall,
        on window: HostClient
    ) async throws -> Answer {
        try await window.call(RPCMethod(call.method, changesState: call.changesState), call)
    }

    private static func engine() -> HostEngine {
        let missing = FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)")
        let keys = FakeDeviceKeys()
        return HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "live"), build: "live"),
            platform: DarwinPlatform(
                processes: TestProcesses(),
                trash: { _ in throw CocoaError(.featureUnsupported) },
                sleepHold: RecordingSleepHold(),
                removesWhatTrashRefuses: true
            ),
            storage: .inMemory,
            adapters: AgentUnderTest.claude.adapters(
                claude: ClaudeFolders(root: missing),
                registry: AgentRegistry([])
            ),
            devices: DeviceParts(
                own: OwnDevices(keys: keys, machine: keys.machine, machineName: { "Live Mac" }),
                proxy: { nil }
            ),
            seams: HostEngine.TestSeams(liveSessions: { AsyncStream { _ in } })
        )
    }

    private func tell(_ what: String, since start: ContinuousClock.Instant) {
        FileHandle.standardError.write(Data("live pairing: \(what) \(ContinuousClock.now - start)\n".utf8))
    }
}
