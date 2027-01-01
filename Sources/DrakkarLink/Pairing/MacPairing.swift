#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct MacPairing: Sendable {
    package static let lifetime: Duration = .seconds(5 * 60)

    package struct Request: Sendable, Hashable {
        package let id: UUID
        package let code: String
        package let link: AgreementPublicKey
        package let phone: PairingPhone
    }

    package enum Event: Sendable, Hashable {
        case asked(Request)
        case send(Envelope)
        case saved
        case left
    }

    private struct Attempt: Sendable {
        let request: Request
        let hello: Envelope
        let state: HandshakeState
        var answer: Envelope?
        var receiving: CipherState?
    }

    private enum Stage: Sendable {
        case waiting
        case asked(Attempt)
        case connected(Attempt, PairedMac?)
        case over
    }

    private let key: AgreementKey
    private let room: RoomNumber
    private let deadline: ContinuousClock.Instant
    private let accepts: @Sendable (PairingPhone) -> Bool
    private let cryptography: any LinkCryptography
    private var secret: PreSharedKey?
    private var stage = Stage.waiting
    private var allowance = HandshakeAllowance()

    package static func make(
        for identity: LinkIdentity,
        relay: String,
        at now: ContinuousClock.Instant,
        cryptography: any LinkCryptography = SwiftCryptography(),
        accepting accepts: @escaping @Sendable (PairingPhone) -> Bool
    ) -> (pairing: Self, link: PairingLink) {
        let secret = PreSharedKey(leading: cryptography.randomBytes(32))
        let link = PairingLink(mac: identity.publicKeys.link, secret: secret, relay: relay)
        let pairing = MacPairing(
            key: identity.link,
            room: link.room(cryptography),
            deadline: now + lifetime,
            accepts: accepts,
            cryptography: cryptography,
            secret: secret
        )
        return (pairing, link)
    }

    private init(
        key: AgreementKey,
        room: RoomNumber,
        deadline: ContinuousClock.Instant,
        accepts: @escaping @Sendable (PairingPhone) -> Bool,
        cryptography: any LinkCryptography,
        secret: PreSharedKey
    ) {
        self.key = key
        self.room = room
        self.deadline = deadline
        self.accepts = accepts
        self.cryptography = cryptography
        self.secret = secret
    }

    package mutating func receive(_ envelope: Envelope, at now: ContinuousClock.Instant) -> Event? {
        guard now < deadline else {
            end()
            return nil
        }
        switch envelope.kind {
        case .handshake: return greet(envelope, at: now)
        case .message: return hear(envelope)
        case .noChannel:
            guard envelope.channel == attempt?.hello.channel else { return nil }
            end()
            return .left
        case .push: return nil
        }
    }

    /// False when `request` is not the one shown now: its code is not the one the user compared.
    package mutating func connect(_ request: UUID, at now: ContinuousClock.Instant) -> Bool {
        guard now < deadline, case .asked(let attempt) = stage, attempt.request.id == request else { return false }
        stage = .connected(attempt, nil)
        return true
    }

    package mutating func answer(with mac: PairedMac) -> Envelope? {
        guard case .connected(var attempt, nil) = stage else { return nil }
        let answer = Self.answer(to: &attempt, with: mac)
        stage = .connected(attempt, mac)
        return answer
    }

    package mutating func end() {
        secret = nil
        stage = .over
    }

    private var attempt: Attempt? {
        switch stage {
        case .asked(let attempt), .connected(let attempt, _): attempt
        case .waiting, .over: nil
        }
    }

    private mutating func greet(_ hello: Envelope, at now: ContinuousClock.Instant) -> Event? {
        if let attempt, attempt.hello.body == hello.body { return attempt.answer.map(Event.send) }
        guard let secret, allowance.take(at: Self.lifetime - (deadline - now)),
            var next = try? read(hello, with: secret)
        else { return nil }
        switch stage {
        case .waiting:
            guard accepts(next.request.phone) else { return nil }
            stage = .asked(next)
            return .asked(next.request)
        case .asked(let attempt):
            guard attempt.request.link == next.request.link, accepts(next.request.phone) else { return nil }
            stage = .asked(next)
            return .asked(next.request)
        case .connected(let attempt, let mac):
            // The keys the user connected, not only the same phone: others were never shown with a code.
            guard attempt.request.link == next.request.link, attempt.request.phone == next.request.phone else {
                return nil
            }
            let answer = mac.flatMap { Self.answer(to: &next, with: $0) }
            stage = .connected(next, mac)
            return answer.map(Event.send)
        case .over:
            return nil
        }
    }

    private func read(_ hello: Envelope, with secret: PreSharedKey) throws -> Attempt {
        var state = try HandshakeState(
            .ikPSK1,
            role: .responder,
            prologue: PairingMessage.prologue(room),
            key: key,
            remoteKey: nil,
            secret: secret,
            cryptography: cryptography
        )
        let phone = try PairingMessage.payload(PairingPhone.self, from: try state.read(hello.body))
        guard let link = state.remoteKey else { throw NoiseError.misused }
        let request = Request(
            id: UUID(),
            code: PairingMessage.code(of: state.hash, cryptography),
            link: link,
            phone: phone
        )
        return Attempt(request: request, hello: hello, state: state)
    }

    private static func answer(to attempt: inout Attempt, with mac: PairedMac) -> Envelope? {
        var state = attempt.state
        guard let payload = try? PairingMessage.bytes(of: mac), let body = try? state.write(payload),
            let ciphers = try? state.split()
        else { return nil }
        let answer = Envelope(.handshake, machine: attempt.hello.machine, channel: attempt.hello.channel, body: body)
        attempt.answer = answer
        attempt.receiving = ciphers.receiving
        return answer
    }

    private mutating func hear(_ message: Envelope) -> Event? {
        guard case .connected(let attempt, _) = stage, message.channel == attempt.hello.channel,
            // A copy: a forged message must not spoil the true one's cipher.
            var receiving = attempt.receiving,
            (try? receiving.decrypt(message.body[...])) == PairingMessage.saved
        else { return nil }
        end()
        return .saved
    }
}
