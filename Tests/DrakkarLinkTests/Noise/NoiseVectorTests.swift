import Testing

@testable import DrakkarLink

struct NoiseVectorTests {
    private static let patterns: [NoisePattern] = [.kk, .ikPSK1, .k]

    @Test(arguments: patterns.indices)
    func messagesAndHashAreThoseOfTheVector(index: Int) throws {
        let pattern = Self.patterns[index]
        let vectors = try fixture("noise-vectors.json", as: NoiseVectors.self).vectors
        let vector = try #require(vectors.first { $0.protocolName == pattern.protocolName })
        var initiator = try HandshakeState(
            pattern,
            role: .initiator,
            prologue: vector.initPrologue.bytes,
            key: #require(AgreementKey(vector.initStatic.bytes)),
            remoteKey: AgreementPublicKey(vector.initRemoteStatic.bytes),
            secret: vector.initPsks.flatMap { PreSharedKey($0[0].bytes) },
            cryptography: TestCryptography(ephemerals: [#require(AgreementKey(vector.initEphemeral.bytes))])
        )
        var responder = try HandshakeState(
            pattern,
            role: .responder,
            prologue: vector.respPrologue.bytes,
            key: #require(AgreementKey(vector.respStatic.bytes)),
            remoteKey: vector.respRemoteStatic.flatMap { AgreementPublicKey($0.bytes) },
            secret: vector.respPsks.flatMap { PreSharedKey($0[0].bytes) },
            cryptography: TestCryptography(
                ephemerals: vector.respEphemeral.flatMap { AgreementKey($0.bytes) }.map { [$0] } ?? []
            )
        )

        let handshake = vector.messages.prefix(pattern.messages.count)
        for (index, message) in handshake.enumerated() {
            let sealed: [UInt8]
            let payload: [UInt8]
            if index.isMultiple(of: 2) {
                sealed = try initiator.write(message.payload.bytes)
                payload = try responder.read(sealed)
            } else {
                sealed = try responder.write(message.payload.bytes)
                payload = try initiator.read(sealed)
            }
            #expect(sealed == message.ciphertext.bytes)
            #expect(payload == message.payload.bytes)
        }
        #expect(initiator.hash == vector.handshakeHash.bytes)
        #expect(responder.hash == vector.handshakeHash.bytes)
        let initiatorKey = try #require(AgreementKey(vector.initStatic.bytes))
        #expect(try responder.remoteKey == cryptography.publicKey(of: initiatorKey))

        var (initiatorSends, initiatorReceives) = try initiator.split()
        var (responderSends, responderReceives) = try responder.split()
        for (index, message) in vector.messages.enumerated().dropFirst(handshake.count) {
            let sealed: [UInt8]
            let payload: [UInt8]
            if pattern.isOneWay || index.isMultiple(of: 2) {
                sealed = try initiatorSends.encrypt(message.payload.bytes)
                payload = try responderReceives.decrypt(sealed[...])
            } else {
                sealed = try responderSends.encrypt(message.payload.bytes)
                payload = try initiatorReceives.decrypt(sealed[...])
            }
            #expect(sealed == message.ciphertext.bytes)
            #expect(payload == message.payload.bytes)
        }
        if pattern.isOneWay { #expect(throws: NoiseError.dead) { try responderSends.encrypt([1]) } }
    }
}
