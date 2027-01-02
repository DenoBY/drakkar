import DrakkarModel
import DrakkarProtocol
import NIOCore
import NIOPosix
import Synchronization

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The protocol's bytes over a unix socket between the host's own processes: a proxy or a newer daemon to the
/// daemon, the daemon to a session.
///
/// NIO reads on its event loop and hands each chunk on at once, so reading never waits for a write. Only writing
/// is paced: `send` returns once the bytes are written. Reading is not, by the protocol's design: credits pace
/// the peer, and the host always reads what comes.
package final class SocketTransport: HostTransport {
    package let incoming: AsyncStream<[UInt8]>
    let peer: Int32
    /// Told as the process connects: later its pid may be another's.
    let isKnown: Bool
    private let channel: any Channel

    fileprivate init(incoming: AsyncStream<[UInt8]>, peer: Int32, isKnown: Bool, channel: any Channel) {
        self.incoming = incoming
        self.peer = peer
        self.isKnown = isKnown
        self.channel = channel
    }

    /// Connects to the socket at `path`, where this user must listen.
    ///
    /// - Returns: The transport and who listens.
    /// - Throws: `UnixSocketError`.
    package static func connect(to path: String) async throws(UnixSocketError) -> (SocketTransport, PeerCredentials) {
        let (descriptor, peer) = try UnixSocket.dial(path)
        let (incoming, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        let adopted = Adopted()
        do {
            let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .channelInitializer { channel in
                    // The channel owns the descriptor from here: one that fails to start closes it itself.
                    adopted.raise()
                    return channel.eventLoop.makeCompletedFuture {
                        try channel.syncOptions?.setOption(.allowRemoteHalfClosure, value: true)
                        try channel.pipeline.syncOperations.addHandler(IncomingBytes(continuation: continuation))
                    }
                }
                .withConnectedSocket(descriptor)
                .get()
            return (SocketTransport(incoming: incoming, peer: peer.pid, isKnown: true, channel: channel), peer)
        } catch {
            // Only a channel never made leaves the descriptor here; closing one NIO closed could close another's.
            if !adopted.isRaised { POSIX.closeDescriptor(descriptor) }
            continuation.finish()
            throw .failed(SystemError("connect", path: path, thrown: error))
        }
    }

    package func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        do {
            try await channel.writeAndFlush(ByteBuffer(bytes: bytes)).get()
        } catch {
            throw TransportClosed()
        }
    }

    package func close() async {
        // Writes go out in order, so this empty one completes after every earlier one: `close()` alone would
        // drop what is still queued.
        try? await channel.writeAndFlush(ByteBuffer()).get()
        try? await channel.close().get()
    }
}

/// A unix socket the host listens on, 0600: the daemon's and each session's.
package final class UnixSocketServer: Sendable {
    /// A transport for each connection, in the order they come; it finishes when the server closes.
    package let connections: AsyncStream<SocketTransport>
    private let channel: any Channel
    /// The socket file as it was bound, so the server removes only its own.
    let identity: FileIdentity?

    private init(connections: AsyncStream<SocketTransport>, channel: any Channel, identity: FileIdentity?) {
        self.connections = connections
        self.channel = channel
        self.identity = identity
    }

    /// Listens at `path`, which must not exist.
    ///
    /// - Returns: The server.
    /// - Throws: `UnixSocketError.failed` when the socket cannot be bound.
    package static func listen(
        at path: String,
        knowing knows: @escaping @Sendable (_ pid: Int32) -> Bool = { _ in false }
    ) async throws(UnixSocketError) -> UnixSocketServer {
        guard path.utf8.count <= HostFolder.socketPathLimit else { throw .tooLong }
        let (connections, accepted) = AsyncStream.makeStream(of: SocketTransport.self)
        let channel: any Channel
        do {
            channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .serverChannelOption(.backlog, value: 128)
                .childChannelOption(.allowRemoteHalfClosure, value: true)
                .childChannelInitializer { channel in
                    PeerCredentials.ofPeer(on: channel).flatMapThrowing { peer in
                        let (incoming, continuation) = AsyncStream.makeStream(of: [UInt8].self)
                        try channel.pipeline.syncOperations.addHandler(IncomingBytes(continuation: continuation))
                        accepted.yield(
                            SocketTransport(
                                incoming: incoming,
                                peer: peer.pid,
                                isKnown: knows(peer.pid),
                                channel: channel
                            )
                        )
                    }
                }
                .bind(unixDomainSocketPath: path)
                .get()
        } catch {
            accepted.finish()
            throw .failed(SystemError("bind", path: path, thrown: error))
        }
        // The process's umask already keeps the socket 0600; this holds whatever the umask.
        chmod(path, 0o600)
        channel.closeFuture.whenComplete { _ in accepted.finish() }
        return UnixSocketServer(connections: connections, channel: channel, identity: FileIdentity(of: path))
    }

    /// Stops taking connections.
    ///
    /// NIO removes a socket still at the path it was bound at; one renamed into place from there stays, for whoever
    /// replaces or removes it (`removeSocket(_:ifStill:)`).
    package func close() async {
        try? await channel.close().get()
    }
}

extension PeerCredentials {
    fileprivate static func ofPeer(on channel: any Channel) -> EventLoopFuture<PeerCredentials> {
        guard let options = channel as? any SocketOptionProvider else {
            return channel.eventLoop.makeFailedFuture(ChannelError.operationUnsupported)
        }
        return options.unsafeGetSocketOption(level: .socket, name: NIOBSDSocket.Option(rawValue: SO_PEERCRED))
    }
}

/// Raised once NIO made a channel of a descriptor, which then owns it.
private final class Adopted: Sendable {
    private let value = Atomic(false)

    var isRaised: Bool { value.load(ordering: .acquiring) }

    func raise() {
        value.store(true, ordering: .releasing)
    }
}

/// Hands each chunk read to the transport's `incoming`, which finishes when the input ends.
private final class IncomingBytes: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private let continuation: AsyncStream<[UInt8]>.Continuation

    init(continuation: AsyncStream<[UInt8]>.Continuation) {
        self.continuation = continuation
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = Self.unwrapInboundIn(data)
        continuation.yield(Array(buffer.readableBytesView))
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case .inputClosed = event as? ChannelEvent { continuation.finish() }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        continuation.finish()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        continuation.finish()
        context.close(promise: nil)
    }
}

extension SystemError {
    fileprivate init(_ call: String, path: String, thrown error: any Error) {
        if let error = error as? IOError {
            self.init(call, path: path, code: error.errnoCode)
        } else {
            DrakkarLog(.host).error("A socket's channel failed", error: error, context: call)
            self.init(call, path: path, reason: ErrorText.of(error))
        }
    }
}
