package enum RoomUse: FixedLength { package static let byteCount = 16 }
package enum MachineUse: FixedLength { package static let byteCount = 16 }
package enum ChannelUse: FixedLength { package static let byteCount = 8 }
package enum ChallengeUse: FixedLength { package static let byteCount = 32 }

package typealias RoomNumber = FixedBytes<RoomUse>
package typealias MachineID = FixedBytes<MachineUse>
package typealias ChannelNumber = FixedBytes<ChannelUse>
package typealias Challenge = FixedBytes<ChallengeUse>

extension MachineID {
    package init(of relayKey: SigningPublicKey, cryptography: any LinkCryptography) {
        self.init(leading: cryptography.sha256(relayKey.bytes))
    }
}

extension ChannelNumber {
    package static func random(_ cryptography: any LinkCryptography) -> ChannelNumber {
        ChannelNumber(leading: cryptography.randomBytes(ChannelUse.byteCount))
    }
}

package enum RelayMember: Sendable, Hashable, Codable {
    case phone
    case machine(MachineID)

    package init(from decoder: any Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        self = name == "phone" ? .phone : .machine(try MachineID(from: decoder))
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .phone: try container.encode("phone")
        case .machine(let id): try container.encode(id)
        }
    }
}

enum RelayRole: String, Sendable, Hashable, Codable {
    case phone, mac, server

    var signedByte: UInt8 {
        switch self {
        case .phone: 1
        case .mac: 2
        case .server: 3
        }
    }
}
