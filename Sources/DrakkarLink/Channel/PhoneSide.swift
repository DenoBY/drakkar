package struct PhoneSide: ChannelSide {
    private struct Handshake: Sendable {
        var state: HandshakeState
        let machine: MachineID
        let deadline: Duration
    }

    private let room: RoomNumber
    private let identity: LinkIdentity
    private let cryptography: any LinkCryptography
    private var handshakes: [ChannelNumber: Handshake] = [:]
    package var table = ChannelTable()

    init(room: RoomNumber, identity: LinkIdentity, cryptography: any LinkCryptography) {
        self.room = room
        self.identity = identity
        self.cryptography = cryptography
    }

    mutating func open(to peer: LinkPeer, at now: Duration) throws(ChannelEnd) -> ChannelNumber {
        let machine = MachineID(of: peer.relay, cryptography: cryptography)
        let number = ChannelNumber(leading: cryptography.randomBytes(ChannelUse.byteCount))
        let prologue = ChannelHandshake.prologue(room: room, phone: identity.publicKeys.relay, machine: peer.relay)
        do {
            var state = try HandshakeState(
                .kk,
                role: .initiator,
                prologue: prologue,
                key: identity.link,
                remoteKey: peer.link,
                cryptography: cryptography
            )
            let message = try state.write([])
            table.reply(Envelope(.handshake, machine: machine, channel: number, body: message))
            handshakes[number] = Handshake(state: state, machine: machine, deadline: now + ChannelHandshake.limit)
        } catch {
            throw .broken
        }
        return number
    }

    mutating func giveUp(_ number: ChannelNumber, at now: Duration) {
        fail(number, .closedHere)
        table.close(number, at: now)
    }

    package mutating func receive(_ envelope: Envelope, at now: Duration) {
        let number = envelope.channel
        // The number is random and the phone's own: a message for an unknown one is a late one of an old channel.
        guard handshakes[number]?.machine == envelope.machine || table.isOpen(number, with: envelope.machine)
        else { return }
        switch envelope.kind {
        case .handshake: finish(number, with: envelope.body, at: now)
        case .message: table.receive(envelope.body, on: number, at: now)
        case .noChannel:
            fail(number, .closedThere)
            table.end(number, .closedThere)
        case .push: break
        }
    }

    package mutating func left(_ member: RelayMember) {
        guard case .machine(let machine) = member else { return }
        for (number, handshake) in handshakes where handshake.machine == machine { fail(number, .peerOffline) }
        table.endAll(with: machine, .peerOffline)
    }

    package mutating func expire(at now: Duration) {
        for (number, handshake) in handshakes where handshake.deadline <= now { fail(number, .notAnswered) }
    }

    package var handshakeDeadline: Duration? { handshakes.values.map(\.deadline).min() }

    private mutating func finish(_ number: ChannelNumber, with answer: [UInt8], at now: Duration) {
        guard var handshake = handshakes.removeValue(forKey: number) else { return }
        do {
            guard try handshake.state.read(answer).isEmpty else { throw ChannelEnd.broken }
            let ciphers = try handshake.state.split()
            table.add(
                ChannelCore(
                    number: number,
                    machine: handshake.machine,
                    ciphers: ciphers,
                    speaksFirst: true,
                    at: now
                )
            )
        } catch {
            table.report(.broken, of: number)
        }
    }

    private mutating func fail(_ number: ChannelNumber, _ reason: ChannelEnd) {
        guard handshakes.removeValue(forKey: number) != nil else { return }
        table.report(reason, of: number)
    }
}
