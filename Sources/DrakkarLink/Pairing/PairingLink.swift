#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct PairingLink: Sendable {
    package enum Failure: Error, Sendable, Hashable {
        case notALink
        case otherVersion
        case unknownRelay
    }

    private static let page = "https://drakkar.run/pair#"
    private static let version: UInt8 = 1
    private static let roomContext = "drakkar-link/1/pair-room"

    package let mac: AgreementPublicKey
    let secret: PreSharedKey
    package let relay: String

    init(mac: AgreementPublicKey, secret: PreSharedKey, relay: String) {
        self.mac = mac
        self.secret = secret
        self.relay = relay
    }

    /// `relays` are those the app knows: a stranger's page may hold a link too, and names a relay of its own.
    package init(_ text: String, relays: Set<String> = [RelayAddress.drakkar.host]) throws(Failure) {
        guard text.utf8.starts(with: Self.page.utf8),
            let bytes = Base64URL.bytes(of: text.utf8.dropFirst(Self.page.utf8.count)), let version = bytes.first
        else { throw .notALink }
        guard version == Self.version else { throw .otherVersion }
        guard bytes.count > 65, let mac = AgreementPublicKey(bytes[1..<33]), let secret = PreSharedKey(bytes[33..<65])
        else { throw .notALink }
        guard let relay = relays.first(where: { $0.utf8.elementsEqual(bytes[65...]) }) else { throw .unknownRelay }
        self.init(mac: mac, secret: secret, relay: relay)
    }

    package var revealed: String {
        Self.page + Base64URL.text(of: [Self.version] + mac.bytes + secret.revealed + Array(relay.utf8))
    }

    package func room(_ cryptography: any LinkCryptography) -> RoomNumber {
        RoomNumber(
            leading: cryptography.hkdf(
                salt: Array(Self.roomContext.utf8),
                secret: secret.revealed,
                byteCount: RoomUse.byteCount
            )
        )
    }
}

extension PairingLink: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    package var description: String { "<pairing link>" }
    package var debugDescription: String { "<pairing link>" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

private enum Base64URL {
    static func text(of bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    static func bytes(of text: some Collection<UInt8>) -> [UInt8]? {
        let plain = text.map { byte in
            switch byte {
            case UInt8(ascii: "-"): UInt8(ascii: "+")
            case UInt8(ascii: "_"): UInt8(ascii: "/")
            default: byte
            }
        }
        let padding = Array(repeating: UInt8(ascii: "="), count: (4 - plain.count % 4) % 4)
        guard let data = Data(base64Encoded: Data(plain + padding)) else { return nil }
        let bytes = Array(data)
        return self.text(of: bytes).utf8.elementsEqual(text) ? bytes : nil
    }
}
