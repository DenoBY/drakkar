import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package enum DeviceCall: Codable, Hashable, Sendable {
    case list
    case begin
    case connect(request: UUID)
    case cancel
    case remove(device: String)
    case unlock
    case setServers([DeviceServer])
    case trust(server: String)
    /// The server keeps exactly these devices of this Mac now.
    case serverKeeps(server: String, devices: [String])
    case proveWindow(DeviceWindowClaim)

    package static let group = "devices"
    package static let methods = [
        "list", "begin", "connect", "cancel", "remove", "unlock", "setServers", "trust", "serverKeeps", "proveWindow",
    ].map { "\(group).\($0)" }

    package var method: String { "\(Self.group).\(name)" }

    private var name: String {
        switch self {
        case .list: "list"
        case .begin: "begin"
        case .connect: "connect"
        case .cancel: "cancel"
        case .remove: "remove"
        case .unlock: "unlock"
        case .setServers: "setServers"
        case .trust: "trust"
        case .serverKeeps: "serverKeeps"
        case .proveWindow: "proveWindow"
        }
    }

    package var changesState: Bool {
        switch self {
        case .begin, .connect, .cancel, .remove, .unlock, .setServers, .serverKeeps: true
        case .list, .trust, .proveWindow: false
        }
    }
}

extension DeviceCall: NamedCall {}

package struct DeviceCode: Codable, Hashable, Sendable {
    package let link: SecretValue
    package let expires: Timestamp

    package init(link: SecretValue, expires: Timestamp) {
        self.link = link
        self.expires = expires
    }
}

package struct DeviceServer: Codable, Hashable, Sendable {
    package let id: String
    package let name: String
    package let link: String
    package let relay: String

    package init(id: String, name: String, link: String, relay: String) {
        self.id = id
        self.name = name
        self.link = link
        self.relay = relay
    }
}

package struct DeviceTrust: Codable, Hashable, Sendable {
    package struct Device: Codable, Hashable, Sendable {
        package let id: String
        package let name: String
        package let link: String
        package let relay: String
        package let push: String

        package init(id: String, name: String, link: String, relay: String, push: String) {
            self.id = id
            self.name = name
            self.link = link
            self.relay = relay
            self.push = push
        }
    }

    package let relay: String
    package let owner: String
    package let devices: [Device]

    package init(relay: String, owner: String, devices: [Device]) {
        self.relay = relay
        self.owner = owner
        self.devices = devices
    }
}

package struct DeviceWindowClaim: Codable, Hashable, Sendable {
    package let hostId: HostID
    package let run: UUID
    package let connection: UUID
    package let challenge: String

    package init(hostId: HostID, run: UUID, connection: UUID, challenge: String) {
        self.hostId = hostId
        self.run = run
        self.connection = connection
        self.challenge = challenge
    }
}

package struct DeviceSignature: Codable, Hashable, Sendable {
    package let signature: String

    package init(signature: String) {
        self.signature = signature
    }
}

extension HostError.RefusalReason {
    package static let devicesFileUnreadable = HostError.RefusalReason(rawValue: "devicesFileUnreadable")
    package static let devicesNotSaved = HostError.RefusalReason(rawValue: "devicesNotSaved")
    package static let deviceKeysRefused = HostError.RefusalReason(rawValue: "deviceKeysRefused")
    package static let deviceKeysLost = HostError.RefusalReason(rawValue: "deviceKeysLost")
    package static let noDeviceKeys = HostError.RefusalReason(rawValue: "noDeviceKeys")
    package static let relayNotReached = HostError.RefusalReason(rawValue: "relayNotReached")
    package static let drakkarTooOld = HostError.RefusalReason(rawValue: "drakkarTooOld")
    package static let requestIsOver = HostError.RefusalReason(rawValue: "requestIsOver")
    package static let serversNotTaken = HostError.RefusalReason(rawValue: "serversNotTaken")
    package static let tooManyDevices = HostError.RefusalReason(rawValue: "tooManyDevices")
}
