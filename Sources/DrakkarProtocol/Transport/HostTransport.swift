/// A reliable, ordered, duplex byte stream to a host: all the protocol needs from a transport.
///
/// Memory on the Mac, the stdio of `ssh … drakkar-host proxy --stdio` for a server, later a
/// WebSocket through the relay. Reading never waits for writing: `incoming` is consumed by its own
/// task, and `send` never holds a lock that reading needs.
package protocol HostTransport: Sendable {
    /// The bytes from the other end, in chunks as they arrive; it finishes when the stream closes.
    ///
    /// It has one consumer.
    var incoming: AsyncStream<[UInt8]> { get }

    /// Writes bytes to the other end.
    ///
    /// - Parameter bytes: Whole frames.
    /// - Throws: `TransportClosed` once the stream is closed.
    func send(_ bytes: [UInt8]) async throws(TransportClosed)

    /// Closes both directions, after the bytes already given to `send`.
    func close() async
}

/// The transport is closed.
package struct TransportClosed: Error, Hashable, Sendable {
    package init() {}
}

/// One end of a transport in memory: the Mac's own host and the protocol's tests.
///
/// The bytes are framed exactly as on ssh, so the in-process host exercises the same protocol.
package final class InMemoryTransport: HostTransport {
    package let incoming: AsyncStream<[UInt8]>
    private let own: AsyncStream<[UInt8]>.Continuation
    private let peer: AsyncStream<[UInt8]>.Continuation

    private init(
        incoming: AsyncStream<[UInt8]>,
        own: AsyncStream<[UInt8]>.Continuation,
        peer: AsyncStream<[UInt8]>.Continuation
    ) {
        self.incoming = incoming
        self.own = own
        self.peer = peer
    }

    /// Creates two connected ends: what one sends, the other reads.
    ///
    /// - Returns: The client's end and the host's end.
    package static func pair() -> (client: InMemoryTransport, host: InMemoryTransport) {
        let (toClient, clientContinuation) = AsyncStream.makeStream(of: [UInt8].self)
        let (toHost, hostContinuation) = AsyncStream.makeStream(of: [UInt8].self)
        return (
            InMemoryTransport(incoming: toClient, own: clientContinuation, peer: hostContinuation),
            InMemoryTransport(incoming: toHost, own: hostContinuation, peer: clientContinuation)
        )
    }

    package func send(_ bytes: [UInt8]) throws(TransportClosed) {
        if case .terminated = peer.yield(bytes) { throw TransportClosed() }
    }

    package func close() {
        own.finish()
        peer.finish()
    }
}
