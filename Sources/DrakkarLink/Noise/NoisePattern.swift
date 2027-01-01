struct NoisePattern: Sendable {
    enum Token: Sendable {
        case e, s, ee, es, se, ss, psk
    }

    let name: String
    let isInitiatorKnown: Bool
    let messages: [[Token]]

    static let kk = NoisePattern(name: "KK", isInitiatorKnown: true, messages: [[.e, .es, .ss], [.e, .ee, .se]])
    static let ikPSK1 = NoisePattern(
        name: "IKpsk1",
        isInitiatorKnown: false,
        messages: [[.e, .es, .s, .ss, .psk], [.e, .ee, .se]]
    )
    static let k = NoisePattern(name: "K", isInitiatorKnown: true, messages: [[.e, .es, .ss]])

    var protocolName: String { "Noise_\(name)_25519_ChaChaPoly_SHA256" }
    var usesSecret: Bool { messages.joined().contains(.psk) }
    var isOneWay: Bool { messages.count == 1 }
}

enum NoiseError: Error, Hashable, Sendable {
    case notAuthentic
    case tooShort
    case tooLong
    case badKey
    case exhausted
    case misused
    case dead
}

let noiseMessageLimit = 65535
