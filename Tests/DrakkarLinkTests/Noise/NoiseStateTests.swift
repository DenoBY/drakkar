import Testing

@testable import DrakkarLink

struct NoiseStateTests {
    private let initiatorKey = cryptography.newAgreementKey()
    private let responderKey = cryptography.newAgreementKey()

    private func handshake(
        _ role: HandshakeState.Role,
        remoteKey: AgreementPublicKey? = nil,
        prologue: [UInt8] = [1],
        cryptography used: any LinkCryptography = cryptography
    ) throws -> HandshakeState {
        let (key, other) = role == .initiator ? (initiatorKey, responderKey) : (responderKey, initiatorKey)
        return try HandshakeState(
            .kk,
            role: role,
            prologue: prologue,
            key: key,
            remoteKey: remoteKey ?? cryptography.publicKey(of: other),
            cryptography: used
        )
    }

    /// The points of low order of Curve25519.
    @Test(arguments: [
        "0000000000000000000000000000000000000000000000000000000000000000",
        "0100000000000000000000000000000000000000000000000000000000000000",
        "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
        "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
        "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
    ])
    func keyOfLowOrderIsRefused(hex: String) throws {
        let point = try #require(AgreementPublicKey(hex: hex))
        var state = try handshake(.initiator, remoteKey: point)
        #expect(throws: NoiseError.badKey) { try state.write([]) }

        var responder = try handshake(.responder)
        #expect(throws: NoiseError.badKey) { try responder.read(point.bytes + Array(repeating: 0, count: 16)) }
    }

    @Test
    func zeroSecretIsRefusedWhateverTheLibrarySays() throws {
        let zeros = TestCryptography(sharedSecret: Array(repeating: 0, count: 32))
        var state = try handshake(.initiator, cryptography: zeros)
        #expect(throws: NoiseError.badKey) { try state.write([]) }
    }

    @Test
    func anotherPrologueIsRefusedAndTheStateStaysDead() throws {
        var initiator = try handshake(.initiator)
        var responder = try handshake(.responder, prologue: [2])
        let hello = try initiator.write([])
        #expect(throws: NoiseError.notAuthentic) { try responder.read(hello) }
        #expect(throws: NoiseError.dead) { try responder.read(hello) }
        #expect(throws: NoiseError.dead) { try responder.write([]) }
        #expect(throws: NoiseError.dead) { try responder.split() }
    }

    @Test
    func messageOutOfTurnIsRefused() throws {
        var initiator = try handshake(.initiator)
        #expect(throws: NoiseError.misused) { try initiator.split() }
        _ = try initiator.write([])
        #expect(throws: NoiseError.misused) { try initiator.write([]) }
    }

    @Test
    func patternWithoutItsKeyOrSecretIsRefused() throws {
        let key = try cryptography.publicKey(of: responderKey)
        #expect(throws: NoiseError.misused) {
            try HandshakeState(
                .kk,
                role: .responder,
                prologue: [],
                key: initiatorKey,
                remoteKey: nil,
                cryptography: cryptography
            )
        }
        #expect(throws: NoiseError.misused) {
            try HandshakeState(
                .ikPSK1,
                role: .initiator,
                prologue: [],
                key: initiatorKey,
                remoteKey: key,
                cryptography: cryptography
            )
        }
    }

    @Test
    func messagesOverTheLimitOfNoiseAreRefused() throws {
        var initiator = try handshake(.initiator)
        #expect(throws: NoiseError.tooLong) { try initiator.write(Array(repeating: 0, count: noiseMessageLimit - 47)) }

        let key = CipherKey(leading: Array(repeating: 1, count: 32))
        var longest = CipherState(key: key, cryptography: cryptography)
        #expect(try longest.encrypt(Array(repeating: 0, count: noiseMessageLimit - 16)).count == noiseMessageLimit)
        #expect(throws: NoiseError.tooLong) {
            try longest.encrypt(Array(repeating: 0, count: noiseMessageLimit - 15))
        }
        var receiving = CipherState(key: key, cryptography: cryptography)
        #expect(throws: NoiseError.tooLong) { try receiving.decrypt(ArraySlice(repeating: 0, count: 65536)) }
    }

    @Test
    func counterDoesNotWrap() throws {
        let key = CipherKey(leading: Array(repeating: 1, count: 32))
        var state = CipherState(key: key, nonce: .max - 1, cryptography: cryptography)
        _ = try state.encrypt([1])
        #expect(throws: NoiseError.exhausted) { try state.encrypt([1]) }
        #expect(throws: NoiseError.dead) { try state.encrypt([1]) }
    }

    @Test
    func cipherIsDeadAfterAForgedMessage() throws {
        let key = CipherKey(leading: Array(repeating: 1, count: 32))
        var sending = CipherState(key: key, cryptography: cryptography)
        var receiving = CipherState(key: key, cryptography: cryptography)
        let sealed = try sending.encrypt([1])
        #expect(throws: NoiseError.notAuthentic) { try receiving.decrypt((sealed + [0])[...]) }
        #expect(throws: NoiseError.dead) { try receiving.decrypt(sealed[...]) }
    }
}
