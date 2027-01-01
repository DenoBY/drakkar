/// Not protected: changing it can only end a channel.
package struct Envelope: Sendable, Hashable {
    enum Kind: UInt8, Sendable {
        case handshake = 0x01
        case message = 0x02
        /// The relay does not say that a machine's connection was replaced: without this the phone would talk to a channel
        /// the machine no longer has.
        case noChannel = 0x03
        /// From a machine to the relay itself, which keeps the token of the device (``PushBody``).
        case push = 0x80
    }

    static let headerBytes = 25
    static let maximumBytes = 64 * 1024

    let kind: Kind
    let machine: MachineID
    let channel: ChannelNumber
    let body: [UInt8]

    init(_ kind: Kind, machine: MachineID, channel: ChannelNumber, body: [UInt8] = []) {
        self.kind = kind
        self.machine = machine
        self.channel = channel
        self.body = body
    }

    init?(_ bytes: [UInt8]) {
        guard (Self.headerBytes...Self.maximumBytes).contains(bytes.count), let kind = Kind(rawValue: bytes[0]),
            let machine = MachineID(bytes[1..<17]), let channel = ChannelNumber(bytes[17..<25])
        else { return nil }
        self.init(kind, machine: machine, channel: channel, body: Array(bytes[25...]))
    }

    var bytes: [UInt8] {
        [kind.rawValue] + machine.bytes + channel.bytes + body
    }
}
