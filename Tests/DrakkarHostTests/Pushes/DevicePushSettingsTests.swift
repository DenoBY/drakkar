import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct DevicePushSettingsTests {
    private let settings = PushSettings(needsMe: true, done: false, automation: true, onlyAway: true)

    private func kept(on engine: HostEngine) async -> [String: PushSettings] {
        await engine.isolated { engine in
            Dictionary(uniqueKeysWithValues: engine.pushes.desk.devices.map { ($0.key.rawValue, $0.value.settings) })
        }
    }

    @Test func theMacKeepsThemUntilTheDeviceIsRemoved() async throws {
        let mac = try await MacWithDevices()
        let paired = try await mac.pair(try mac.phone())
        let other = try await mac.pair(try mac.phone("iPad Pro", kind: .iPad))
        for device in [paired, other] {
            let (_, client) = try await mac.client(of: device)
            _ = try await client.call(.pushSettings, settings)
        }
        #expect(await kept(on: mac.host.engine) == [paired.id: settings, other.id: settings])
        try await mac.call(.remove(device: paired.id))
        #expect(await kept(on: mac.host.engine) == [other.id: settings])
    }

    @Test func aServerKeepsThemOverEachListOfItsMac() async throws {
        let mac = try await MacWithDevices()
        let paired = try await mac.pair(try mac.phone())
        let server = try ServerWithDevices(network: mac.network)
        let (given, window) = try await server.given(by: mac)
        #expect(await eventually { try await server.isIn(paired) })
        let (connection, _) = try await mac.client(of: paired)
        let client = try await paired.call(given, on: connection)
        _ = try await client.call(.pushSettings, settings)
        try await server.sync(given, of: mac, over: window)
        #expect(await kept(on: server.host.engine) == [paired.id: settings])
        try await mac.call(.remove(device: paired.id))
        try await server.sync(given, of: mac, over: window)
        #expect(await kept(on: server.host.engine).isEmpty)
    }
}
