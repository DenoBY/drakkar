import Foundation

@testable import DrakkarLink

struct HexBytes: Decodable, Hashable, Sendable {
    var bytes: [UInt8]

    init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let bytes = Hex.bytes(of: text) else { throw CocoaError(.fileReadCorruptFile) }
        self.bytes = bytes
    }
}

func fixture<Value: Decodable>(_ name: String, as type: Value.Type) throws -> Value {
    let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/\(name)")
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(type, from: Data(contentsOf: file))
}

struct NoiseVectors: Decodable {
    var vectors: [NoiseVector]
}

struct NoiseVector: Decodable, Sendable {
    struct Message: Decodable, Sendable {
        var payload: HexBytes
        var ciphertext: HexBytes
    }

    var protocolName: String
    var initPrologue: HexBytes
    var initPsks: [HexBytes]?
    var initStatic: HexBytes
    var initEphemeral: HexBytes
    var initRemoteStatic: HexBytes
    var respPrologue: HexBytes
    var respPsks: [HexBytes]?
    var respStatic: HexBytes
    var respEphemeral: HexBytes?
    var respRemoteStatic: HexBytes?
    var handshakeHash: HexBytes
    var messages: [Message]
}

struct RelayVectors: Decodable {
    struct Key: Decodable {
        var seed: HexBytes
        var `public`: SigningPublicKey
    }

    struct Keys: Decodable {
        var phone: Key
        var mac: Key
        var owner: Key
        var server: Key
    }

    struct MachineIDs: Decodable {
        var mac: MachineID
        var server: MachineID
    }

    struct Statement: Decodable {
        var role: RelayRole?
        var message: HexBytes
        var signature: Signature
    }

    struct EnvelopeVector: Decodable {
        var kind: UInt8
        var machine: MachineID
        var channel: ChannelNumber
        var body: HexBytes
        var bytes: HexBytes
    }

    var keys: Keys
    var machineIds: MachineIDs
    var room: RoomNumber
    var address: String
    var nonce: Challenge
    var auth: [Statement]
    var remove: Statement
    var close: Statement
    var envelope: EnvelopeVector

    var pair: PairKeys { PairKeys(phone: keys.phone.public, mac: keys.mac.public, owner: keys.owner.public) }

    static func load() throws -> RelayVectors {
        try fixture("relay-vectors.json", as: RelayVectors.self)
    }
}
