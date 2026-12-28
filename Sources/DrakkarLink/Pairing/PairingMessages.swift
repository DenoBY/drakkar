import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct PairingPhone: Sendable, Hashable, Codable {
    package let relay: SigningPublicKey
    package let push: AgreementPublicKey
    package let kind: DeviceKind
    package let model: PlainLine

    package init(relay: SigningPublicKey, push: AgreementPublicKey, kind: DeviceKind, model: PlainLine) {
        self.relay = relay
        self.push = push
        self.kind = kind
        self.model = model
    }
}

package struct PairedMac: Sendable, Hashable, Codable {
    package struct Server: Sendable, Hashable, Codable {
        package let name: PlainLine
        package let link: AgreementPublicKey
        package let relay: SigningPublicKey

        package init(name: PlainLine, link: AgreementPublicKey, relay: SigningPublicKey) {
            self.name = name
            self.link = link
            self.relay = relay
        }
    }

    package let name: PlainLine
    package let relay: SigningPublicKey
    package let owner: SigningPublicKey
    package let servers: [Server]

    package init(name: PlainLine, relay: SigningPublicKey, owner: SigningPublicKey, servers: [Server]) {
        self.name = name
        self.relay = relay
        self.owner = owner
        self.servers = servers
    }
}

enum PairingMessage {
    static let saved: [UInt8] = [1]
    private static let codeContext = "drakkar-link/1/pair-code"

    static func prologue(_ room: RoomNumber) -> [UInt8] {
        Array("drakkar-link/1/pair".utf8) + room.bytes
    }

    static func code(of hash: [UInt8], _ cryptography: any LinkCryptography) -> String {
        let bytes = cryptography.hkdf(salt: Array(codeContext.utf8), secret: hash, byteCount: 8)
        let digits = String(bytes.reduce(0) { $0 << 8 | UInt64($1) } % 10_000)
        return String(repeating: "0", count: 4 - digits.count) + digits
    }

    static func bytes(of payload: some Encodable) throws -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Array(try encoder.encode(payload))
    }

    static func payload<Payload: Decodable>(_ type: Payload.Type, from bytes: [UInt8]) throws -> Payload {
        try JSONDecoder().decode(type, from: Data(bytes))
    }
}
