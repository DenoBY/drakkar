enum ChannelMessage: Sendable, Hashable {
    case bytes([UInt8])
    /// The host protocol's credits count only DATA, while the relay hangs up on a receiver for whatever it has not taken.
    case received(UInt64)

    static let mostBytes = 60 * 1024

    init(_ text: [UInt8]) throws(ChannelEnd) {
        let body = text.dropFirst()
        switch text.first {
        case 0 where (1...Self.mostBytes).contains(body.count):
            self = .bytes(Array(body))
        case 1 where body.count == 8:
            self = .received(body.reduce(0) { $0 << 8 | UInt64($1) })
        default:
            throw .broken
        }
    }

    var text: [UInt8] {
        switch self {
        case .bytes(let bytes): [0] + bytes
        case .received(let count): [1] + (0..<8).reversed().map { UInt8(truncatingIfNeeded: count >> ($0 * 8)) }
        }
    }
}
