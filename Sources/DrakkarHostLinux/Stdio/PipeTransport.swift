import DrakkarProtocol
import NIOCore
import NIOPosix

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The protocol's bytes over a pair of file descriptors: the stdin and stdout of `drakkar-host proxy --stdio`,
/// which ssh connects to the Mac.
///
/// NIO reads on its event loop and hands each chunk on at once, so reading never waits for a write. Only writing
/// is paced: `send` returns once the bytes are written. Reading is not, by the protocol's design: credits pace
/// the peer, and the host always reads what comes.
package final class PipeTransport: HostTransport {
    package let incoming: AsyncStream<[UInt8]>
    private let channel: any Channel
    private let modes: [Mode]

    private init(incoming: AsyncStream<[UInt8]>, channel: any Channel, modes: [Mode]) {
        self.incoming = incoming
        self.channel = channel
        self.modes = modes
    }

    /// A descriptor's file status flags before NIO took it.
    private struct Mode {
        var descriptor: Int32
        var flags: Int32
    }

    /// Takes over this process's stdin and stdout.
    ///
    /// - Returns: The transport; stdout carries nothing else from now on.
    /// - Throws: `PipeTransportError` when either is a regular file or the event loop refuses it.
    package static func standardIO() async throws(PipeTransportError) -> PipeTransport {
        try await open(input: STDIN_FILENO, output: STDOUT_FILENO)
    }

    /// Takes over copies of `input` and `output`; the originals stay open.
    ///
    /// - Parameters:
    ///   - input: The descriptor the peer's bytes come from: a pipe, a socket or a terminal.
    ///   - output: The descriptor the bytes to the peer go to, of the same kinds.
    /// - Returns: The transport.
    /// - Throws: `PipeTransportError` when either is a regular file or the event loop refuses it.
    private static func open(input: Int32, output: Int32) async throws(PipeTransportError) -> PipeTransport {
        // epoll takes no regular file: NIO would fail it later with a less useful error.
        guard isStream(input), isStream(output) else { throw .notAStream }
        let copies = (input: dup(input), output: dup(output))
        guard copies.input >= 0, copies.output >= 0 else {
            let failure = SystemError("dup")
            if copies.input >= 0 { POSIX.closeDescriptor(copies.input) }
            if copies.output >= 0 { POSIX.closeDescriptor(copies.output) }
            throw .unusable(failure.description)
        }
        // A copy shares its file's mode with the original: NIO makes both non-blocking.
        let modes = [input, output].map { Mode(descriptor: $0, flags: fcntl($0, F_GETFL)) }
        let (incoming, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        do {
            let channel = try await NIOPipeBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                // stdin may end before the answers to it are written: the output stays open until `close()`.
                .channelOption(.allowRemoteHalfClosure, value: true)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(IncomingBytes(continuation: continuation))
                    }
                }
                .takingOwnershipOfDescriptors(input: copies.input, output: copies.output)
                .get()
            return PipeTransport(incoming: incoming, channel: channel, modes: modes)
        } catch {
            // A failed bootstrap leaves the descriptors to their owner.
            POSIX.closeDescriptor(copies.input)
            POSIX.closeDescriptor(copies.output)
            continuation.finish()
            throw .unusable(String(describing: error))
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

    /// Waits until the transport is closed, by either side, and gives stdin and stdout back their mode: a
    /// terminal left non-blocking breaks the shell that runs next on it.
    package func closed() async {
        try? await channel.closeFuture.get()
        for mode in modes where mode.flags >= 0 {
            _ = fcntl(mode.descriptor, F_SETFL, mode.flags)
        }
    }

    private static func isStream(_ descriptor: Int32) -> Bool {
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { return false }
        let kind = status.st_mode & S_IFMT
        return kind == S_IFIFO || kind == S_IFSOCK || kind == S_IFCHR
    }
}

/// stdin or stdout cannot carry the protocol.
package enum PipeTransportError: Error, Hashable, Sendable, CustomStringConvertible {
    /// One of them is a regular file or missing: they must be pipes, sockets or a terminal.
    case notAStream
    /// The event loop refused them.
    case unusable(String)

    package var description: String {
        switch self {
        case .notAStream: "stdin and stdout must be pipes, sockets or a terminal, not files."
        case .unusable(let reason): "stdin and stdout cannot be used: \(reason)"
        }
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
