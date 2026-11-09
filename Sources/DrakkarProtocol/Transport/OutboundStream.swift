/// A stream this side sends on one connection, such as a terminal's input: it never moves to another.
package struct OutboundStream: Sendable {
    /// The stream's id, which the call that opened it named.
    package let id: UInt32
    private let connection: FrameConnection

    package init(id: UInt32, connection: FrameConnection) {
        self.id = id
        self.connection = connection
    }

    /// Queues a chunk of the stream without waiting: terminal input goes before everything else.
    ///
    /// - Parameters:
    ///   - bytes: At most `DataChunk.maximumBytes`.
    ///   - offset: The stream position of the first byte.
    ///   - flags: The chunk's flags, such as `input`.
    /// - Throws: `HostError.offline` once the connection ended, `HostError.internal` for a chunk over the limit.
    package func send(_ bytes: [UInt8], at offset: UInt64, flags: DataFlags) throws(HostError) {
        do {
            try connection.send(DataChunk(stream: id, offset: offset, flags: flags, bytes: bytes))
        } catch is FrameError {
            throw .internal
        } catch {
            throw .offline
        }
    }
}

/// A stream each way on one connection: the peer's, such as a terminal's output, and this side's, its input.
package struct TwoWayStream: Sendable {
    package let inbound: InboundStream
    package let outbound: OutboundStream

    package init(inbound: InboundStream, outbound: OutboundStream) {
        self.inbound = inbound
        self.outbound = outbound
    }
}
