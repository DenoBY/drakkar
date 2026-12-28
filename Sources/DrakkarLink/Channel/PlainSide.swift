package struct PlainSide: ChannelSide {
    package var table = ChannelTable()

    package mutating func receive(_ envelope: Envelope, at now: Duration) {
        table.pass(envelope)
    }

    package mutating func left(_ member: RelayMember) {}
    package mutating func expire(at now: Duration) {}
    package var handshakeDeadline: Duration? { nil }
}
