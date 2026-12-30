/// One unit of the host protocol on the wire: `u32 length | u8 kind | payload`.
///
/// `length` is big-endian and counts the kind byte and the payload. Every multi-byte field of a
/// payload is big-endian too.
package enum Frame: Sendable, Hashable {
    /// One JSON-RPC 2.0 object as UTF-8 JSON: a request, a response, a notification or an event.
    case rpc([UInt8])
    /// Bytes of a stream: a terminal, a file, a large response, a transfer.
    case data(DataChunk)
    /// Bytes the sender of this frame has processed.
    case credit(Credit)
    /// A heartbeat that also measures the round trip.
    case ping(Ping)
    /// The echo of a `ping`.
    case pong(Ping)

    /// The largest value of the length field: kind byte plus payload.
    package static let maximumLength = 1 << 20
    /// The largest JSON object an `rpc` frame carries; anything larger goes through a stream.
    package static let maximumRPCBytes = 256 * 1024

    /// The kind byte of the frame.
    package var kind: FrameKind {
        switch self {
        case .rpc: .rpc
        case .data: .data
        case .credit: .credit
        case .ping: .ping
        case .pong: .pong
        }
    }

    /// Checks the limits a sender must respect, so `encode(into:)` never writes a frame the peer drops.
    ///
    /// - Throws: `FrameError.payloadTooLarge` for an RPC object over `maximumRPCBytes` or a chunk
    ///   over `DataChunk.maximumBytes`.
    package func validate() throws(FrameError) {
        switch self {
        case .rpc(let json) where json.count > Self.maximumRPCBytes:
            throw .payloadTooLarge(kind: .rpc, size: json.count)
        case .data(let chunk) where chunk.bytes.count > DataChunk.maximumBytes:
            throw .payloadTooLarge(kind: .data, size: chunk.bytes.count)
        default:
            return
        }
    }

    /// Appends the frame's wire bytes to `buffer`; the frame must pass `validate()`.
    package func encode(into buffer: inout [UInt8]) {
        switch self {
        case .rpc(let json):
            buffer.appendHeader(kind: .rpc, payloadCount: json.count)
            buffer.append(contentsOf: json)
        case .data(let chunk):
            buffer.appendHeader(kind: .data, payloadCount: DataChunk.headerSize + chunk.bytes.count)
            buffer.appendBigEndian(chunk.stream)
            buffer.appendBigEndian(chunk.epoch)
            buffer.appendBigEndian(chunk.offset)
            buffer.append(chunk.flags.rawValue)
            buffer.append(contentsOf: chunk.bytes)
        case .credit(let credit):
            buffer.appendHeader(kind: .credit, payloadCount: Credit.size)
            buffer.appendBigEndian(credit.stream)
            buffer.appendBigEndian(credit.consumed)
        case .ping(let ping), .pong(let ping):
            buffer.appendHeader(kind: kind, payloadCount: Ping.size)
            buffer.appendBigEndian(ping.nonce)
            buffer.appendBigEndian(ping.sentAtMonotonicNanos)
        }
    }

    /// The number of the frame's wire bytes.
    package var encodedCount: Int {
        let header = 5
        switch self {
        case .rpc(let json): return header + json.count
        case .data(let chunk): return header + DataChunk.headerSize + chunk.bytes.count
        case .credit: return header + Credit.size
        case .ping, .pong: return header + Ping.size
        }
    }

    /// The frame's wire bytes; the frame must pass `validate()`.
    package var encoded: [UInt8] {
        var buffer: [UInt8] = []
        encode(into: &buffer)
        return buffer
    }
}

/// The kind byte of a frame.
///
/// A kind this build does not know ends the connection with a version error: new kinds come only
/// with a capability both sides announced in `initialize`.
package struct FrameKind: RawRepresentable, Hashable, Sendable {
    package let rawValue: UInt8

    package init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    package static let rpc = FrameKind(rawValue: 0x01)
    package static let data = FrameKind(rawValue: 0x02)
    package static let credit = FrameKind(rawValue: 0x03)
    package static let ping = FrameKind(rawValue: 0x04)
    package static let pong = FrameKind(rawValue: 0x05)

    /// Kinds this build reads.
    package static let known: Set<FrameKind> = [.rpc, .data, .credit, .ping, .pong]

    /// Kinds that were retired: their numbers are never given to a new kind.
    package static let retired: Set<FrameKind> = []
}

/// The payload of a `data` frame: a piece of one stream.
package struct DataChunk: Sendable, Hashable {
    /// The stream; the side that sends its bytes numbers it.
    package var stream: UInt32
    /// The stream's epoch: a snapshot of a new epoch replaces everything of the older ones.
    package var epoch: UInt32
    /// The stream position of the first byte.
    package var offset: UInt64
    package var flags: DataFlags
    package var bytes: [UInt8]

    /// The largest `bytes` of one chunk: a larger piece would hold back frames queued behind it.
    package static let maximumBytes = 32 * 1024
    /// The size of the fixed fields before `bytes`.
    package static let headerSize = 17

    package init(stream: UInt32, epoch: UInt32 = 0, offset: UInt64, flags: DataFlags = [], bytes: [UInt8]) {
        self.stream = stream
        self.epoch = epoch
        self.offset = offset
        self.flags = flags
        self.bytes = bytes
    }

    /// Whether the chunk counts against the connection's credit window.
    ///
    /// Terminal input is never held back for credits, so neither side counts it.
    package var countsTowardCredit: Bool { !flags.contains(.input) }
}

/// Flags of a `data` frame; bits this build does not know are kept and ignored.
package struct DataFlags: OptionSet, Sendable, Hashable {
    package let rawValue: UInt8

    package init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// The bytes are a screen snapshot; the live stream goes on from `offset`.
    package static let snapshot = DataFlags(rawValue: 1 << 0)
    /// The stream is over.
    package static let end = DataFlags(rawValue: 1 << 1)
    /// Terminal input, client to host.
    package static let input = DataFlags(rawValue: 1 << 2)
    /// The screen at the stream's end, flagged `snapshot` too and of a newer epoch.
    ///
    /// It is for a client whose queue dropped DATA before the end: a send queue to a client sends it, this flag
    /// cleared, only after such a drop.
    package static let lastScreen = DataFlags(rawValue: 1 << 3)
    /// The snapshot holds the last rows of the history alone: there are earlier ones.
    package static let hasEarlier = DataFlags(rawValue: 1 << 4)
}

/// The payload of a `credit` frame.
package struct Credit: Sendable, Hashable {
    /// The stream, or `connectionStream` for the whole connection.
    package var stream: UInt32
    /// All counted bytes processed so far, not the increment: a lost order or a repeat cannot skew it.
    package var consumed: UInt64

    /// The stream number that stands for the whole connection.
    package static let connectionStream: UInt32 = 0
    static let size = 12

    package init(stream: UInt32 = Credit.connectionStream, consumed: UInt64) {
        self.stream = stream
        self.consumed = consumed
    }
}

/// The payload of `ping` and `pong` frames.
package struct Ping: Sendable, Hashable {
    package var nonce: UInt64
    /// The sender's monotonic clock when the ping left; the pong echoes it back.
    package var sentAtMonotonicNanos: UInt64

    static let size = 16

    package init(nonce: UInt64, sentAtMonotonicNanos: UInt64) {
        self.nonce = nonce
        self.sentAtMonotonicNanos = sentAtMonotonicNanos
    }
}

extension [UInt8] {
    fileprivate mutating func appendHeader(kind: FrameKind, payloadCount: Int) {
        appendBigEndian(UInt32(1 + payloadCount))
        append(kind.rawValue)
    }

    fileprivate mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }
}
