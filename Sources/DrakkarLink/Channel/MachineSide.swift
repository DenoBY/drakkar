/// Anybody who saw a handshake's first message can repeat it, so a channel counts, and ends the one before it,
/// only once a message came over it: that takes the phone's key now.
package struct MachineSide: ChannelSide {
    private struct Unproven: Sendable {
        var channel: ChannelCore
        let deadline: Duration
    }

    private let phone: LinkPeer
    private let prologue: [UInt8]
    private let identity: LinkIdentity
    private let machine: MachineID
    private let cryptography: any LinkCryptography
    private var unproven: Unproven?
    private var current: ChannelNumber?
    private var allowance = HandshakeAllowance()
    package var table = ChannelTable()

    init(room: RoomNumber, identity: LinkIdentity, phone: LinkPeer, cryptography: any LinkCryptography) {
        self.phone = phone
        self.identity = identity
        self.cryptography = cryptography
        machine = MachineID(of: identity.publicKeys.relay, cryptography: cryptography)
        prologue = ChannelHandshake.prologue(room: room, phone: phone.relay, machine: identity.publicKeys.relay)
    }

    package mutating func receive(_ envelope: Envelope, at now: Duration) {
        expire(at: now)
        let number = envelope.channel
        let isKnown = number == unproven?.channel.number || table.contains(number)
        switch envelope.kind {
        case .handshake:
            if !isKnown, allowance.take(at: now) { answer(envelope.body, on: number, at: now) }
        case .message:
            if number == unproven?.channel.number {
                prove(envelope.body, at: now)
            } else if isKnown {
                table.receive(envelope.body, on: number, at: now)
            } else {
                refuse(number)
            }
        case .noChannel:
            if number == unproven?.channel.number { unproven = nil }
            table.end(number, .closedThere)
        case .push: break
        }
    }

    mutating func push(_ body: PushBody, as number: ChannelNumber) {
        table.reply(Envelope(.push, machine: machine, channel: number, body: body.bytes))
    }

    package mutating func left(_ member: RelayMember) {
        guard member == .phone else { return }
        unproven = nil
        table.endAll(with: machine, .peerOffline)
    }

    package mutating func expire(at now: Duration) {
        if let unproven, unproven.deadline <= now { self.unproven = nil }
    }

    package var handshakeDeadline: Duration? { unproven?.deadline }

    private mutating func answer(_ message: [UInt8], on number: ChannelNumber, at now: Duration) {
        do {
            var state = try HandshakeState(
                .kk,
                role: .responder,
                prologue: prologue,
                key: identity.link,
                remoteKey: phone.link,
                cryptography: cryptography
            )
            guard try state.read(message).isEmpty else { throw ChannelEnd.broken }
            let answer = try state.write([])
            let channel = ChannelCore(
                number: number,
                machine: machine,
                ciphers: try state.split(),
                speaksFirst: false,
                at: now
            )
            unproven = Unproven(channel: channel, deadline: now + ChannelHandshake.limit)
            table.reply(Envelope(.handshake, machine: machine, channel: number, body: answer))
        } catch {
            refuse(number)
        }
    }

    private mutating func prove(_ sealed: [UInt8], at now: Duration) {
        guard var channel = unproven?.channel else { return }
        unproven = nil
        do {
            let bytes = try channel.receive(sealed, at: now)
            if let current { table.end(current, .replaced) }
            current = channel.number
            table.add(channel)
            if let bytes { table.deliver(bytes, of: channel.number) }
        } catch {
            refuse(channel.number)
        }
    }

    private mutating func refuse(_ number: ChannelNumber) {
        table.reply(Envelope(.noChannel, machine: machine, channel: number))
    }
}
