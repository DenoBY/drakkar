import Testing

@testable import DrakkarLink

struct RelayVectorTests {
    private let vectors: RelayVectors

    init() throws {
        vectors = try .load()
    }

    @Test
    func roomAndMachinesHaveTheRelaysNames() throws {
        #expect(vectors.pair.room(cryptography) == vectors.room)
        #expect(MachineID(of: vectors.keys.mac.public, cryptography: cryptography) == vectors.machineIds.mac)
        #expect(MachineID(of: vectors.keys.server.public, cryptography: cryptography) == vectors.machineIds.server)
        for key in [vectors.keys.phone, vectors.keys.mac, vectors.keys.owner, vectors.keys.server] {
            #expect(try cryptography.publicKey(of: #require(SigningKey(key.seed.bytes))) == key.public)
        }
    }

    @Test
    func entryIsSignedOverTheRelaysBytes() throws {
        #expect(vectors.auth.count == 3)
        for vector in vectors.auth {
            let role = try #require(vector.role)
            let key = [
                RelayRole.phone: vectors.keys.phone, .mac: vectors.keys.mac, .server: vectors.keys.server,
            ][role]?.public
            let message = SignedStatement.auth(
                address: vectors.address,
                room: vectors.room,
                role: role,
                challenge: vectors.nonce,
                cryptography: cryptography
            )
            #expect(message == vector.message.bytes)
            #expect(cryptography.isValid(vector.signature, of: message, by: try #require(key)))
        }
    }

    @Test
    func endOfAPairIsSignedOverTheRelaysBytes() throws {
        let remove = SignedStatement.remove(vectors.pair, room: vectors.room)
        #expect(remove == vectors.remove.message.bytes)
        #expect(cryptography.isValid(vectors.remove.signature, of: remove, by: vectors.keys.owner.public))
        let close = SignedStatement.close(room: vectors.room)
        #expect(close == vectors.close.message.bytes)
        #expect(cryptography.isValid(vectors.close.signature, of: close, by: vectors.keys.phone.public))
    }

    @Test
    func envelopeHasTheRelaysBytes() throws {
        let vector = vectors.envelope
        let kind = try #require(Envelope.Kind(rawValue: vector.kind))
        let envelope = Envelope(kind, machine: vector.machine, channel: vector.channel, body: vector.body.bytes)
        #expect(envelope.bytes == vector.bytes.bytes)
        #expect(Envelope(vector.bytes.bytes) == envelope)
    }

    @Test
    func closureIsGenuineOnlyWithTheKnownKeysAndTheirSignature() throws {
        let removed = PairClosure(way: .removed, signature: vectors.remove.signature, keys: vectors.pair)
        let left = PairClosure(way: .left, signature: vectors.close.signature, keys: vectors.pair)
        #expect(isGenuine(removed))
        #expect(isGenuine(left))

        #expect(!isGenuine(PairClosure(way: .left, signature: vectors.remove.signature, keys: vectors.pair)))
        #expect(!isGenuine(PairClosure(way: .removed, signature: vectors.close.signature, keys: vectors.pair)))

        let stranger = try newIdentity()
        let other = stranger.publicKeys.relay
        let forged = PairKeys(phone: vectors.pair.phone, mac: vectors.pair.mac, owner: other)
        let signature = try cryptography.sign(SignedStatement.remove(forged, room: vectors.room), with: stranger.relay)
        #expect(!isGenuine(PairClosure(way: .removed, signature: signature, keys: forged)))
        #expect(!isGenuine(PairClosure(way: .removed, signature: signature, keys: forged), owner: other))
        #expect(!isGenuine(removed, phone: other))
        #expect(!isGenuine(removed, owner: other))
        #expect(!isGenuine(removed, room: room))
    }

    private func isGenuine(
        _ closure: PairClosure,
        room: RoomNumber? = nil,
        phone: SigningPublicKey? = nil,
        owner: SigningPublicKey? = nil
    ) -> Bool {
        closure.isGenuine(
            room: room ?? vectors.room,
            phone: phone ?? vectors.keys.phone.public,
            owner: owner ?? vectors.keys.owner.public,
            cryptography: cryptography
        )
    }

    @Test
    func requestsThatEndAPairCarryTheirSignatures() throws {
        let owner = try #require(SigningKey(vectors.keys.owner.seed.bytes))
        let phone = try #require(SigningKey(vectors.keys.phone.seed.bytes))
        let remove = try RelayRequest.remove(vectors.pair, owner: owner, cryptography: cryptography)
        let close = try RelayRequest.close(vectors.room, phone: phone, cryptography: cryptography)
        guard case .remove(let removal) = remove, case .close(let leaving) = close else {
            Issue.record("another request")
            return
        }
        #expect(isGenuine(PairClosure(way: .removed, signature: removal, keys: vectors.pair)))
        #expect(isGenuine(PairClosure(way: .left, signature: leaving, keys: vectors.pair)))
    }
}
