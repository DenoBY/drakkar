#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

enum RelayReply: Sendable, Hashable {
    case challenge(Challenge)
    case welcome(RelayWelcome)
    case presence(RelayMember, isOnline: Bool)
    case servers([SigningPublicKey])
    case closed(PairClosure)
    case push(PushReply)
    case tokenKept(Bool)
    case other

    init(_ text: String) throws {
        let data = Data(text.utf8)
        let decoder = JSONDecoder()
        switch try decoder.decode(Typed.self, from: data).type {
        case "challenge":
            self = .challenge(try decoder.decode(ChallengeBody.self, from: data).nonce)
        case "welcome":
            self = .welcome(try decoder.decode(RelayWelcome.self, from: data))
        case "presence":
            let body = try decoder.decode(PresenceBody.self, from: data)
            self = .presence(body.id, isOnline: body.online)
        case "servers":
            self = .servers(try decoder.decode(ServersBody.self, from: data).keys)
        case "closed":
            let body = try decoder.decode(ClosedBody.self, from: data)
            let keys = PairKeys(phone: body.phone, mac: body.mac, owner: body.owner)
            self = .closed(PairClosure(way: body.how, signature: body.signature, keys: keys))
        // The channels do not end over a word about a notification.
        case "push":
            self = (try? decoder.decode(PushReply.self, from: data)).map(Self.push) ?? .other
        case "push-token":
            self = (try? decoder.decode(TokenBody.self, from: data)).map { .tokenKept($0.stored) } ?? .other
        default:
            self = .other
        }
    }

    private struct Typed: Decodable {
        var type: String
    }

    private struct ChallengeBody: Decodable {
        var nonce: Challenge
    }

    private struct PresenceBody: Decodable {
        var id: RelayMember
        var online: Bool
    }

    private struct ServersBody: Decodable {
        var keys: [SigningPublicKey]
    }

    private struct TokenBody: Decodable {
        var stored: Bool
    }

    private struct ClosedBody: Decodable {
        var how: PairClosure.Way
        var signature: Signature
        var phone: SigningPublicKey
        var mac: SigningPublicKey
        var owner: SigningPublicKey
    }
}

package struct RelayWelcome: Sendable, Hashable, Decodable {
    package var created: Bool
    package var online: [RelayMember]
    package var minApp: String
    package var limits: RelayLimits
}

package struct RelayLimits: Sendable, Hashable, Decodable {
    package var messageBytes: Int
    package var bytesPerSecond: Int
    package var burstBytes: Int
    package var messagesPerSecond: Int
    package var burstMessages: Int

    var areUsable: Bool {
        messageBytes >= Envelope.maximumBytes && min(bytesPerSecond, burstBytes, messagesPerSecond, burstMessages) > 0
    }
}
