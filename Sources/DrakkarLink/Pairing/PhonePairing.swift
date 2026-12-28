import DrakkarModel
import DrakkarProtocol

/// The phone's side of one code; it keeps its ``entry`` key for as long as it asks, or the relay takes it for another.
package struct PhonePairing: Sendable {
    package enum End: Error, Sendable, Hashable {
        case cancelledOnMac
        case expired
        case usedByAnother
        case updateRequired
    }

    package enum Next: Sendable, Hashable {
        case enterNow
        case enterLater
        case over(End)
    }

    package let room: RoomNumber
    package let entry: LinkIdentity
    package let code: String
    /// Sent anew at each entry and each time the Mac comes back: the relay keeps nothing for one who is away.
    package let hello: Envelope
    private let keys: LinkPeer
    private let state: HandshakeState
    private var sending: CipherState?
    private var wasLetIn = false

    package init(
        link: PairingLink,
        identity: LinkIdentity,
        push: AgreementPublicKey,
        kind: DeviceKind,
        model: String,
        cryptography: any LinkCryptography = SwiftCryptography()
    ) throws {
        room = link.room(cryptography)
        entry = try .new(cryptography)
        keys = identity.publicKeys
        var state = try HandshakeState(
            .ikPSK1,
            role: .initiator,
            prologue: PairingMessage.prologue(room),
            key: identity.link,
            remoteKey: link.mac,
            secret: link.secret,
            cryptography: cryptography
        )
        let phone = PairingPhone(relay: identity.publicKeys.relay, push: push, kind: kind, model: PlainLine(model))
        let body = try state.write(try PairingMessage.bytes(of: phone))
        hello = Envelope(
            .handshake,
            machine: MachineID(leading: Array(repeating: 0, count: MachineUse.byteCount)),
            channel: ChannelNumber(leading: cryptography.randomBytes(ChannelUse.byteCount)),
            body: body
        )
        code = PairingMessage.code(of: state.hash, cryptography)
        self.state = state
    }

    package mutating func entered() {
        wasLetIn = true
    }

    package mutating func receive(_ envelope: Envelope) -> PairedMac? {
        guard envelope.kind == .handshake, envelope.channel == hello.channel else { return nil }
        // A copy: a forged answer must not spoil the handshake for the true one.
        var state = state
        guard let mac = try? PairingMessage.payload(PairedMac.self, from: try state.read(envelope.body)),
            let ciphers = try? state.split(),
            Set([keys.relay, mac.relay, mac.owner] + mac.servers.map(\.relay)).count == 3 + mac.servers.count
        else { return nil }
        sending = ciphers.sending
        return mac
    }

    /// To be sent only once the phone keeps the answer: after it the code is gone.
    package func saved() -> Envelope? {
        var sending = sending
        guard let body = try? sending?.encrypt(PairingMessage.saved) else { return nil }
        return Envelope(.message, machine: hello.machine, channel: hello.channel, body: body)
    }

    package var goodbye: Envelope {
        Envelope(.noChannel, machine: hello.machine, channel: hello.channel)
    }

    package func next(after end: RelayEnd) -> Next {
        switch end {
        // Said of a code that burned and of one whose time is over: the next entry tells which.
        case .refused(.closed): .enterNow
        case .refused(.alreadyUsed): .over(wasLetIn ? .cancelledOnMac : .usedByAnother)
        case .refused(.unknownRoom): .over(.expired)
        case .refused(.updateRequired): .over(.updateRequired)
        default: .enterLater
        }
    }
}
