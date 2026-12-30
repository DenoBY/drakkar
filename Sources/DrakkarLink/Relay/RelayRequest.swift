#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package enum RelayRequest: Sendable, Hashable {
    case servers([SigningPublicKey])
    case remove(Signature)
    case close(Signature)
    case burn
    /// From a phone; `nil` has the relay forget the token it keeps.
    case pushToken(PushToken?)

    package static func remove(
        _ keys: PairKeys,
        owner: SigningKey,
        cryptography: any LinkCryptography
    ) throws(CryptographyFailure) -> Self {
        .remove(try keys.removal(by: owner, cryptography: cryptography))
    }

    package static func close(
        _ room: RoomNumber,
        phone: SigningKey,
        cryptography: any LinkCryptography
    ) throws(CryptographyFailure) -> Self {
        .close(try cryptography.sign(SignedStatement.close(room: room), with: phone))
    }

    var text: String {
        switch self {
        case .servers(let keys): RelayText.of(Body(type: "servers", keys: keys))
        case .remove(let signature): RelayText.of(Body(type: "remove", signature: signature))
        case .close(let signature): RelayText.of(Body(type: "close", signature: signature))
        case .burn: RelayText.of(Body(type: "burn"))
        case .pushToken(let token):
            RelayText.of(Body(type: "push-token", token: token?.hex, environment: token?.environment))
        }
    }

    private struct Body: Encodable {
        var type: String
        var keys: [SigningPublicKey]?
        var signature: Signature?
        var token: String?
        var environment: PushToken.Environment?
    }
}

package enum RelayMachine: Sendable, Hashable {
    case mac(creating: RoomCreation?)
    case server
}

package enum RelayEntrant: Sendable, Hashable {
    case phone(version: String)
    case machine(RelayMachine)

    var role: RelayRole {
        switch self {
        case .phone: .phone
        case .machine(.mac): .mac
        case .machine(.server): .server
        }
    }
}

package enum RoomCreation: Sendable, Hashable, Encodable {
    case pair(phone: SigningPublicKey, owner: SigningPublicKey)
    case code

    package func encode(to encoder: any Encoder) throws {
        switch self {
        case .code:
            var container = encoder.singleValueContainer()
            try container.encode(true)
        case .pair(let phone, let owner):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(phone, forKey: .phone)
            try container.encode(owner, forKey: .owner)
        }
    }

    private enum CodingKeys: CodingKey {
        case phone, owner
    }
}

struct RelayAuth: Encodable {
    let type = "auth"
    let role: RelayRole
    let key: SigningPublicKey
    let signature: Signature
    let app: String?
    let build: String?
    let create: RoomCreation?

    init(_ entrant: RelayEntrant, build: String?, key: SigningPublicKey, signature: Signature) {
        role = entrant.role
        self.key = key
        self.signature = signature
        if case .phone(let version) = entrant { app = version } else { app = nil }
        if case .machine = entrant { self.build = build.flatMap(Self.version) } else { self.build = nil }
        if case .machine(.mac(let creation)) = entrant { create = creation } else { create = nil }
    }

    /// The version of `build` as the relay takes it, one to three numbers: another word would end the connection.
    private static func version(of build: String) -> String? {
        let numbers = build.prefix { $0 != "+" }.split(separator: ".", omittingEmptySubsequences: false)
        let areNumbers = numbers.allSatisfy { number in
            (1...5).contains(number.utf8.count) && number.utf8.allSatisfy { (0x30...0x39).contains($0) }
        }
        return areNumbers && (1...3).contains(numbers.count) ? numbers.joined(separator: ".") : nil
    }
}

enum RelayText {
    static func of(_ message: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // Strings, lists and `true` only: nothing here can fail to encode.
        return (try? encoder.encode(message)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
    }
}
