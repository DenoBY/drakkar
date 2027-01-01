struct HandshakeState: Sendable {
    enum Role: Sendable {
        case initiator, responder
    }

    private let pattern: NoisePattern
    private let role: Role
    private let cryptography: any LinkCryptography
    private let key: AgreementKey
    private let publicKey: AgreementPublicKey
    private let secret: PreSharedKey?
    private var ephemeral: AgreementKey?
    private(set) var remoteKey: AgreementPublicKey?
    private var remoteEphemeral: AgreementPublicKey?
    private var symmetric: SymmetricState
    private var messagesDone = 0
    private var isDead = false

    init(
        _ pattern: NoisePattern,
        role: Role,
        prologue: [UInt8],
        key: AgreementKey,
        remoteKey: AgreementPublicKey?,
        secret: PreSharedKey? = nil,
        cryptography: any LinkCryptography
    ) throws(NoiseError) {
        let knowsRemote = role == .initiator || pattern.isInitiatorKnown
        guard (remoteKey != nil) == knowsRemote, (secret != nil) == pattern.usesSecret else { throw .misused }
        self.pattern = pattern
        self.role = role
        self.cryptography = cryptography
        self.key = key
        self.remoteKey = remoteKey
        self.secret = secret
        do { publicKey = try cryptography.publicKey(of: key) } catch { throw .badKey }
        symmetric = SymmetricState(protocolName: pattern.protocolName, cryptography: cryptography)
        symmetric.mixHash(prologue)
        let (initiator, responder) = role == .initiator ? (publicKey, remoteKey) : (remoteKey, publicKey)
        if pattern.isInitiatorKnown, let initiator { symmetric.mixHash(initiator.bytes) }
        if let responder { symmetric.mixHash(responder.bytes) }
    }

    var hash: [UInt8] { symmetric.hash }

    var isFinished: Bool { messagesDone == pattern.messages.count }

    mutating func write(_ payload: [UInt8]) throws(NoiseError) -> [UInt8] {
        let tokens = try beginMessage(writing: true)
        var message: [UInt8] = []
        for token in tokens {
            switch token {
            case .e:
                let key = cryptography.newAgreementKey()
                let publicKey: AgreementPublicKey
                do { publicKey = try cryptography.publicKey(of: key) } catch { throw .badKey }
                mixEphemeral(publicKey)
                ephemeral = key
                message += publicKey.bytes
            case .s:
                message += try symmetric.encryptAndHash(publicKey.bytes)
            default:
                try mix(token)
            }
        }
        guard message.count + payload.count + symmetric.overhead <= noiseMessageLimit else { throw .tooLong }
        message += try symmetric.encryptAndHash(payload)
        endMessage()
        return message
    }

    mutating func read(_ message: [UInt8]) throws(NoiseError) -> [UInt8] {
        let tokens = try beginMessage(writing: false)
        guard message.count <= noiseMessageLimit else { throw .tooLong }
        var rest = message[...]
        for token in tokens {
            switch token {
            case .e:
                let key = AgreementPublicKey(leading: Array(try takeKey(from: &rest, overhead: 0)))
                mixEphemeral(key)
                remoteEphemeral = key
            case .s:
                let sealed = try takeKey(from: &rest, overhead: symmetric.overhead)
                remoteKey = AgreementPublicKey(leading: try symmetric.decryptAndHash(sealed))
            default:
                try mix(token)
            }
        }
        let payload = try symmetric.decryptAndHash(rest)
        endMessage()
        return payload
    }

    func split() throws(NoiseError) -> (sending: CipherState, receiving: CipherState) {
        guard !isDead else { throw .dead }
        guard isFinished else { throw .misused }
        var (initiator, responder) = symmetric.split()
        // Noise forbids the direction back in a one-way pattern.
        if pattern.isOneWay { responder = CipherState(key: nil, cryptography: cryptography) }
        return role == .initiator ? (initiator, responder) : (responder, initiator)
    }

    /// Dead until the message is through: whatever fails in between leaves the handshake so.
    private mutating func beginMessage(writing: Bool) throws(NoiseError) -> [NoisePattern.Token] {
        guard !isDead else { throw .dead }
        isDead = true
        let isInitiatorsTurn = messagesDone.isMultiple(of: 2)
        guard !isFinished, writing == (isInitiatorsTurn == (role == .initiator)) else { throw .misused }
        return pattern.messages[messagesDone]
    }

    private mutating func endMessage() {
        messagesDone += 1
        isDead = false
    }

    private mutating func mixEphemeral(_ key: AgreementPublicKey) {
        symmetric.mixHash(key.bytes)
        if pattern.usesSecret { symmetric.mixKey(key.bytes) }
    }

    private mutating func mix(_ token: NoisePattern.Token) throws(NoiseError) {
        switch (token, role) {
        case (.ee, _): symmetric.mixKey(try agree(ephemeral, remoteEphemeral))
        case (.ss, _): symmetric.mixKey(try agree(key, remoteKey))
        case (.es, .initiator), (.se, .responder): symmetric.mixKey(try agree(ephemeral, remoteKey))
        case (.es, .responder), (.se, .initiator): symmetric.mixKey(try agree(key, remoteEphemeral))
        case (.psk, _):
            guard let secret else { throw .misused }
            symmetric.mixKeyAndHash(secret.revealed)
        case (.e, _), (.s, _): throw .misused
        }
    }

    private func agree(_ own: AgreementKey?, _ other: AgreementPublicKey?) throws(NoiseError) -> [UInt8] {
        guard let own, let other else { throw .misused }
        do { return try cryptography.sharedSecret(own, with: other) } catch { throw .badKey }
    }

    private func takeKey(from rest: inout ArraySlice<UInt8>, overhead: Int) throws(NoiseError) -> ArraySlice<UInt8> {
        let count = 32 + overhead
        guard rest.count >= count else { throw .tooShort }
        defer { rest = rest.dropFirst(count) }
        return rest.prefix(count)
    }
}
