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
    /// `nil` while no server has anything to hear.
    package var delivery: DeviceDelivery?

    package init(
        devices: [PairedDevice] = [],
        leaving: [LeavingDevice] = [],
        pairing: DevicePairing? = nil,
        trouble: DevicesTrouble? = nil,
        delivery: DeviceDelivery? = nil
    ) {
        self.devices = devices
        self.leaving = leaving
        self.pairing = pairing
        self.trouble = trouble
        self.delivery = delivery
    }
}

package struct DeviceDelivery: Codable, Hashable, Sendable {
    package struct Server: Codable, Hashable, Sendable {
        package let server: DeviceServer
        package let rooms: Set<String>

        package init(server: DeviceServer, rooms: Set<String>) {
            self.server = server
            self.rooms = rooms
        }
    }

    package let owner: String?
    /// Whose keys this Mac has no more: a server would keep their removed devices for ever.
    package let lostOwners: [String]
    package let servers: [Server]

    package init(owner: String?, lostOwners: [String] = [], servers: [Server] = []) {
        self.owner = owner
        self.lostOwners = lostOwners
        self.servers = servers
    }
}

package struct PairedDevice: Codable, Hashable, Sendable {
    package let id: String
    package let name: String
    package let kind: DeviceKind
    package let addedAt: Timestamp
    package let isConnected: Bool
    package let lastSeen: Timestamp?

    package init(
        id: String,
        name: String,
        kind: DeviceKind,
        addedAt: Timestamp,
        isConnected: Bool,
        lastSeen: Timestamp?
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.addedAt = addedAt
        self.isConnected = isConnected
        self.lastSeen = lastSeen
    }
}

package struct LeavingDevice: Codable, Hashable, Sendable {
    package let id: String
    package let name: String
    package let kind: DeviceKind
    package let removedAt: Timestamp
    package let isRelayTold: Bool
    package let untoldServers: [String]

    package init(
        id: String,
        name: String,
        kind: DeviceKind,
        removedAt: Timestamp,
        isRelayTold: Bool,
        untoldServers: [String]
    ) {
        self.id = id
        self.name = name
        self.kind = kind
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
    case asking(request: UUID, code: String, kind: DeviceKind, model: String, expires: Timestamp)
    case over(End)
}

package enum DevicesTrouble: Codable, Hashable, Sendable {
    case keysRefused(reason: String)
    /// The Mac's keys are not those its devices know: they have to be removed and paired anew.
    case keysLost
    case fileUnreadable
    /// The list did not read and was set aside: whoever was paired has to be paired anew.
    case listLost
    /// The relay lets in no Mac of this build.
    case updateRequired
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
