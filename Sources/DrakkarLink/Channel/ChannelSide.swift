package protocol ChannelSide: Sendable {
    var table: ChannelTable { get set }

    mutating func receive(_ envelope: Envelope, at now: Duration)
    mutating func left(_ member: RelayMember)
    mutating func expire(at now: Duration)
    var handshakeDeadline: Duration? { get }
}

enum ChannelHandshake {
    static let limit: Duration = .seconds(15)
    private static let version = 1

    static func prologue(room: RoomNumber, phone: SigningPublicKey, machine: SigningPublicKey) -> [UInt8] {
        Array("drakkar-link/\(version)/channel".utf8) + room.bytes + phone.bytes + machine.bytes
    }
}
