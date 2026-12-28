import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct DevicesState: Codable, Hashable, Sendable {
    package var devices: [PairedDevice]
    package var leaving: [LeavingDevice]
    package var pairing: DevicePairing?
    package var trouble: DevicesTrouble?

    package init(
        devices: [PairedDevice] = [],
        leaving: [LeavingDevice] = [],
        pairing: DevicePairing? = nil,
        trouble: DevicesTrouble? = nil
    ) {
        self.devices = devices
        self.leaving = leaving
        self.pairing = pairing
        self.trouble = trouble
    }
}

package struct PairedDevice: Codable, Hashable, Sendable {
    package let id: String
    package let name: String
    package let addedAt: Timestamp
    package let isConnected: Bool
    package let lastSeen: Timestamp?

    package init(id: String, name: String, addedAt: Timestamp, isConnected: Bool, lastSeen: Timestamp?) {
        self.id = id
        self.name = name
        self.addedAt = addedAt
        self.isConnected = isConnected
        self.lastSeen = lastSeen
    }
}

package struct LeavingDevice: Codable, Hashable, Sendable {
    package let id: String
    package let name: String
    package let removedAt: Timestamp
    package let isRelayTold: Bool
    package let untoldServers: [String]

    package init(id: String, name: String, removedAt: Timestamp, isRelayTold: Bool, untoldServers: [String]) {
        self.id = id
        self.name = name
        self.removedAt = removedAt
        self.isRelayTold = isRelayTold
        self.untoldServers = untoldServers
    }
}

package enum DevicePairing: Codable, Hashable, Sendable {
    package enum End: String, Codable, Hashable, Sendable {
        case cancelled
        case cancelledOnDevice
        case expired
    }

    case waiting(expires: Timestamp)
    case asking(request: UUID, code: String, model: String, expires: Timestamp)
    case over(End)
}

package enum DevicesTrouble: Codable, Hashable, Sendable {
    case keysRefused(reason: String)
    /// The Mac's keys are not those its devices know: they have to be removed and paired anew.
    case keysLost
    case fileUnreadable
}

package struct ServerOfMac: Codable, Hashable, Sendable {
    package let name: String
    package let link: String
    package let relay: String

    package init(name: String, link: String, relay: String) {
        self.name = name
        self.link = link
        self.relay = relay
    }
}
