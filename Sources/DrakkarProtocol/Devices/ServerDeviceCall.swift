import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package enum ServerDeviceCall: Codable, Hashable, Sendable {
    case challenge
    case prove(owner: String, signature: String)
    case sync(DeviceTrust)

    package static let proofMethods = ["devices.challenge", "devices.prove"]
    package static let syncMethod = "devices.sync"
    package static let methods = proofMethods + [syncMethod]

    package var method: String {
        switch self {
        case .challenge: Self.proofMethods[0]
        case .prove: Self.proofMethods[1]
        case .sync: Self.syncMethod
        }
    }
}

extension ServerDeviceCall: NamedCall {}

package struct DeviceChallenge: Codable, Hashable, Sendable {
    package let connection: UUID
    package let challenge: String

    package init(connection: UUID, challenge: String) {
        self.connection = connection
        self.challenge = challenge
    }
}

package struct KeptDevices: Codable, Hashable, Sendable {
    package let devices: [String]

    package init(devices: [String]) {
        self.devices = devices
    }
}

package struct ServerDeviceKeys: Codable, Hashable, Sendable {
    package let link: String
    package let relay: String

    package init(link: String, relay: String) {
        self.link = link
        self.relay = relay
    }

    package var areTwoKeys: Bool {
        let digits = Set("0123456789abcdef".utf8)
        return link != relay && [link, relay].allSatisfy { $0.utf8.count == 64 && $0.utf8.allSatisfy(digits.contains) }
    }
}

extension HostError.RefusalReason {
    package static let devicesNotTaken = HostError.RefusalReason(rawValue: "devicesNotTaken")
    package static let noDevicesFolder = HostError.RefusalReason(rawValue: "noDevicesFolder")
}
