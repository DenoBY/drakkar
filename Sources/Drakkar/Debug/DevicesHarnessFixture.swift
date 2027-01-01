#if DEBUG
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import Foundation

/// The devices of the harness states, kept in memory: no key, no relay and no phone.
///
/// States (`DRAKKAR_HARNESS=app`): settings-devices (two devices), -first (none yet, the code at once), -add (the code
/// over the list), -preparing (the code asked for), -asking, -expired, -offline (the relay not reached), -standings
/// (every line a device may have), -remove (the question), -keys (Keychain refused), -lost (the keys gone), -damaged
/// (the list started anew), -unreadable, -outdated (the relay wants a newer Drakkar), -full (64 devices).
@MainActor
enum DevicesHarnessFixture {
    private static let prefix = "settings-devices"

    static func store(for state: String) -> DevicesStore? {
        guard state.hasPrefix(prefix) else { return nil }
        let store = DevicesStore(host: SampleDevices(state: String(state.dropFirst(prefix.count + 1))))
        store.start()
        return store
    }

    static func show(_ state: String, on store: DevicesStore) async {
        while store.devices.isEmpty, store.pairing == nil, store.problem == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        switch String(state.dropFirst(prefix.count + 1)) {
        case "add", "preparing", "asking", "expired", "offline": store.showCode()
        case "remove":
            if let device = store.devices.first { store.askToRemove(device) }
        default: break
        }
    }
}

nonisolated private struct SampleDevices: DevicesHost {
    private static let linkToNowhere = "https://drakkar.run/pair#" + String(repeating: "sample-code", count: 10)

    let state: String
    private let expires = Timestamp(Date().addingTimeInterval(4 * 60 + 32))

    init(state: String) {
        self.state = state
    }

    private var code: DevicePairing? {
        switch state {
        case "asking": .asking(request: UUID(), code: "4821", kind: .iPhone, model: "iPhone 17", expires: expires)
        case "expired": .over(.expired)
        default: .waiting(expires: expires)
        }
    }

    func states() -> AsyncStream<DevicesState> {
        AsyncStream { continuation in
            var shown = DevicesState(devices: devices, leaving: leaving, trouble: trouble)
            // The end of a code counts only once the code itself was told of.
            shown.pairing = .waiting(expires: expires)
            continuation.yield(shown)
            shown.pairing = code
            continuation.yield(shown)
        }
    }

    private var devices: [PairedDevice] {
        let hour: TimeInterval = 3600
        let phone = device("iPhone 17", isConnected: true, seen: 0)
        let old = device("Old iPhone", seen: 24 * 24 * hour)
        switch state {
        case "first", "damaged", "unreadable": return []
        case "connected": return [phone, device("iPad Pro", .iPad, isConnected: true, seen: 0)]
        case "standings":
            return [
                phone, device("iPad Pro (11-inch) (3rd generation)", .iPad, seen: 5 * 60),
                device("iPhone 15", seen: 30 * hour), old,
                device("iPhone Air", seen: nil), device("", DeviceKind(rawValue: "Vision"), seen: 3 * hour),
            ]
        case "full": return (1...DeviceLimits.devices).map { device("iPhone \($0)", seen: 24 * hour) }
        default: return [phone, old]
        }
    }

    private func device(
        _ name: String,
        _ kind: DeviceKind = .iPhone,
        isConnected: Bool = false,
        seen: TimeInterval?
    ) -> PairedDevice {
        PairedDevice(
            id: UUID().uuidString,
            name: name,
            kind: kind,
            addedAt: Timestamp(Date().addingTimeInterval(-120)),
            isConnected: isConnected,
            lastSeen: seen.map { Timestamp(Date().addingTimeInterval(-$0)) }
        )
    }

    private var leaving: [LeavingDevice] {
        guard state == "standings" else { return [] }
        return [("iPhone 12", false, ["dev-1", "dev-2"]), ("iPhone 13", false, []), ("iPhone 14", true, ["dev-1"])]
            .map { name, isRelayTold, servers in
                LeavingDevice(
                    id: name,
                    name: name,
                    kind: .iPhone,
                    removedAt: Timestamp(Date()),
                    isRelayTold: isRelayTold,
                    untoldServers: servers
                )
            }
    }

    private var trouble: DevicesTrouble? {
        switch state {
        case "keys": .keysRefused(reason: "macOS has to ask you first.")
        case "lost": .keysLost
        case "damaged": .listLost
        case "unreadable": .fileUnreadable
        case "outdated": .updateRequired
        default: nil
        }
    }

    func begin() async throws(HostError) -> DeviceCode {
        switch state {
        case "offline": throw .refused(.relayNotReached)
        case "preparing": try? await Task.sleep(for: .seconds(3600))
        default: break
        }
        return DeviceCode(link: SecretValue(Self.linkToNowhere), expires: expires)
    }

    func connect(_ request: UUID) async throws(HostError) -> DevicesState { DevicesState() }
    func cancel() async throws(HostError) -> DevicesState { DevicesState() }
    func remove(_ device: String) async throws(HostError) -> DevicesState { DevicesState() }
    func unlock() async throws(HostError) -> DevicesState { DevicesState() }
}
#endif
