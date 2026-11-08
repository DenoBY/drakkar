/// A broken frame; the connection that read or would send it ends.
package enum FrameError: Error, Sendable, Hashable {
    /// The length field is over `Frame.maximumLength`.
    case tooLong(length: Int)
    /// The length field is zero: there is no kind byte.
    case empty
    /// A kind this build does not know: the peer speaks a newer protocol.
    case unknownKind(UInt8)
    /// The payload does not have the size its kind requires.
    case malformed(kind: FrameKind, size: Int)
    /// The payload is over its kind's limit.
    case payloadTooLarge(kind: FrameKind, size: Int)
}

/// Cuts a byte stream into frames, however the stream splits them.
///
/// Parsing is by bytes only: nothing here goes through `String`, where `"\r\n"` is one `Character`.
package struct FrameDecoder: Sendable {
    private var buffer: [UInt8] = []
    private var start = 0

    package init() {}

    /// Bytes read but not yet given out as a frame.
    package var pendingByteCount: Int { buffer.count - start }

    /// Adds bytes read from the transport.
    package mutating func append(_ bytes: some Sequence<UInt8>) {
        if start > 0, start >= buffer.count / 2 {
            buffer.removeSubrange(0..<start)
            start = 0
        }
        buffer.append(contentsOf: bytes)
    }

    /// Takes the next whole frame.
    ///
    /// - Returns: The frame, or `nil` until more bytes arrive.
    /// - Throws: `FrameError` as soon as the header shows the frame is broken, without waiting for
    ///   its payload.
    package mutating func next() throws(FrameError) -> Frame? {
        guard pendingByteCount >= 4 else { return nil }
        let length = Int(readUInt32(at: start))
        guard length > 0 else { throw .empty }
        guard length <= Frame.maximumLength else { throw .tooLong(length: length) }
        guard pendingByteCount >= 5 else { return nil }
        let kind = FrameKind(rawValue: buffer[start + 4])
        guard FrameKind.known.contains(kind) else { throw .unknownKind(kind.rawValue) }
        guard pendingByteCount >= 4 + length else { return nil }
        let payload = (start + 5)..<(start + 4 + length)
        start += 4 + length
        return try frame(kind: kind, payload: payload)
    }

    private func frame(kind: FrameKind, payload: Range<Int>) throws(FrameError) -> Frame {
        switch kind {
        case .rpc:
            guard payload.count <= Frame.maximumRPCBytes else {
                throw .payloadTooLarge(kind: kind, size: payload.count)
            }
            return .rpc(Array(buffer[payload]))
        case .data:
            guard payload.count >= DataChunk.headerSize else { throw .malformed(kind: kind, size: payload.count) }
            let bytes = (payload.lowerBound + DataChunk.headerSize)..<payload.upperBound
            guard bytes.count <= DataChunk.maximumBytes else { throw .payloadTooLarge(kind: kind, size: bytes.count) }
            let at = payload.lowerBound
            return .data(
                DataChunk(
                    stream: readUInt32(at: at),
                    epoch: readUInt32(at: at + 4),
                    offset: readUInt64(at: at + 8),
                    flags: DataFlags(rawValue: buffer[at + 16]),
                    bytes: Array(buffer[bytes])
                )
            )
        case .credit:
            guard payload.count == Credit.size else { throw .malformed(kind: kind, size: payload.count) }
            let at = payload.lowerBound
            return .credit(Credit(stream: readUInt32(at: at), consumed: readUInt64(at: at + 4)))
        default:
            guard payload.count == Ping.size else { throw .malformed(kind: kind, size: payload.count) }
            let at = payload.lowerBound
            let ping = Ping(nonce: readUInt64(at: at), sentAtMonotonicNanos: readUInt64(at: at + 8))
            return kind == .ping ? .ping(ping) : .pong(ping)
        }
    }

    private func readUInt32(at index: Int) -> UInt32 {
        buffer[index..<(index + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func readUInt64(at index: Int) -> UInt64 {
        buffer[index..<(index + 8)].reduce(0) { $0 << 8 | UInt64($1) }
    }
}
