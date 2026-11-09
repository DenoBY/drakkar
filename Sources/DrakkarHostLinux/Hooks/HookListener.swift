import Logging
import NIOCore
import NIOHTTP1
import NIOPosix
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where the agents of this host report their hooks: a port on 127.0.0.1 and the token each request carries.
///
/// It is kept in `state/hooks.json`, 0600, so a daemon that replaces another listens on the same port with the
/// same token: the agents started before keep reporting.
package struct HookEndpoint: Codable, Hashable, Sendable {
    package var port: Int
    package var token: String

    /// A fresh random token: 32 bytes in hex.
    static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in
            let byte = UInt8.random(in: .min ... .max, using: &generator)
            return String(byte, radix: 16).leftPadded(to: 2)
        }
        .joined()
    }

    /// The endpoint kept in `file`, `nil` when there is none or it holds something else.
    static func kept(in file: String) -> HookEndpoint? {
        guard let bytes = try? HostFolder.readOwnFile(file) else { return nil }
        guard let endpoint = try? JSONDecoder().decode(HookEndpoint.self, from: Data(bytes)),
            (1...65535).contains(endpoint.port), endpoint.token.utf8.count == 64
        else { return nil }
        return endpoint
    }

    /// Keeps the endpoint in `file`.
    func keep(in file: String) throws(HostFolderError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let json = try? encoder.encode(self) else { return }
        try HostFolder.replaceFile(file, with: Array(json) + Array("\n".utf8))
    }
}

/// The daemon's listener for the agents' hooks, HTTP/1 on 127.0.0.1.
///
/// A request without the token gets 403; with it, 404: no hook route is served yet. Any local process can
/// connect, so a connection is closed after ``idleTimeout`` without a byte, at most ``connectionLimit`` are
/// open at once, and headers are limited to ``headerLimit`` bytes.
package final class HookListener: Sendable {
    /// How long a connection may stay silent.
    static let idleTimeout = TimeAmount.seconds(10)
    /// The connections open at once; one more is closed at once.
    static let connectionLimit = 64
    /// The bytes of a request's headers.
    static let headerLimit = 16 * 1024

    package let endpoint: HookEndpoint
    private let channel: any Channel

    private init(endpoint: HookEndpoint, channel: any Channel) {
        self.endpoint = endpoint
        self.channel = channel
    }

    /// Listens on the endpoint kept in `file`, made and kept there the first time.
    ///
    /// A kept port another program holds by now is replaced by a new one, with the same token, and the change
    /// is kept and logged: agents started with the old port no longer reach the host.
    ///
    /// - Returns: The listener, `nil` when no port could be had or the endpoint cannot be kept.
    package static func start(keptIn file: String, logger: Logger) async -> HookListener? {
        let kept = HookEndpoint.kept(in: file)
        let token = kept?.token ?? HookEndpoint.makeToken()
        var channel: (any Channel)?
        if let kept {
            do {
                channel = try await bind(port: kept.port, token: token)
            } catch {
                logger.error("The hook port \(kept.port) cannot be had again, another one is taken: \(error)")
            }
        }
        if channel == nil {
            do {
                channel = try await bind(port: 0, token: token)
            } catch {
                logger.error("The hook listener cannot listen on 127.0.0.1: \(error)")
                return nil
            }
        }
        guard let channel, let port = channel.localAddress?.port else {
            logger.error("The hook listener has no port.")
            return nil
        }
        let endpoint = HookEndpoint(port: port, token: token)
        if endpoint != kept {
            do {
                try endpoint.keep(in: file)
            } catch {
                logger.error("The hook endpoint cannot be kept: \(error)")
                try? await channel.close().get()
                return nil
            }
        }
        return HookListener(endpoint: endpoint, channel: channel)
    }

    /// Stops listening, which lets the port go for the daemon that takes over.
    package func close() async {
        try? await channel.close().get()
    }

    /// What the request decoder takes: headers of at most ``headerLimit`` bytes.
    private static var decoderLimits: NIOHTTPDecoderLimitConfiguration {
        var limits = NIOHTTPDecoderLimitConfiguration()
        limits.maxHeaderFieldSize = headerLimit
        limits.maxHeaderListSize = headerLimit
        limits.maxHeaderFieldCount = 64
        return limits
    }

    private static func bind(port: Int, token: String) async throws -> any Channel {
        let open = OpenConnections()
        let limits = decoderLimits
        return try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            // The port a daemon just let go may still have connections in TIME_WAIT.
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                guard open.admit(within: connectionLimit) else { return channel.close() }
                channel.closeFuture.whenComplete { _ in open.release() }
                return channel.eventLoop.makeCompletedFuture {
                    let operations = channel.pipeline.syncOperations
                    try operations.addHandler(IdleStateHandler(readTimeout: idleTimeout))
                    try operations.addHandler(HTTPResponseEncoder())
                    try operations.addHandler(ByteToMessageHandler(HTTPRequestDecoder(limitConfiguration: limits)))
                    try operations.addHandler(HTTPServerProtocolErrorHandler())
                    try operations.addHandler(HookRequests(token: token))
                }
            }
            .bind(host: "127.0.0.1", port: port)
            .get()
    }
}

/// The connections a listener has open.
private final class OpenConnections: Sendable {
    private let count = Mutex(0)

    /// Counts one more, unless `limit` are open.
    func admit(within limit: Int) -> Bool {
        count.withLock { count in
            guard count < limit else { return false }
            count += 1
            return true
        }
    }

    func release() {
        count.withLock { $0 -= 1 }
    }
}

/// Answers each request by its token, then closes the connection.
private final class HookRequests: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    /// The header the token comes in, as on the Mac.
    static let tokenHeader = "X-Drakkar-Token"

    private let token: String
    private var status: HTTPResponseStatus?

    init(token: String) {
        self.token = token
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is IdleStateHandler.IdleStateEvent {
            context.close(promise: nil)
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch Self.unwrapInboundIn(data) {
        case .head(let head):
            let sent = head.headers.first(name: Self.tokenHeader)
            status = sent.map { Self.constantTimeEqual($0, token) } == true ? .notFound : .forbidden
        case .body:
            break
        case .end:
            var headers = HTTPHeaders()
            headers.add(name: "Content-Length", value: "0")
            headers.add(name: "Connection", value: "close")
            let head = HTTPResponseHead(version: .http1_1, status: status ?? .badRequest, headers: headers)
            context.write(Self.wrapOutboundOut(.head(head)), promise: nil)
            let bound = NIOLoopBound(context, eventLoop: context.eventLoop)
            context.writeAndFlush(Self.wrapOutboundOut(.end(nil))).whenComplete { _ in
                bound.value.close(promise: nil)
            }
            status = nil
        }
    }

    /// Compares without leaving the length of the matching prefix in the time taken.
    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

extension String {
    fileprivate func leftPadded(to length: Int) -> String {
        String(repeating: "0", count: max(0, length - count)) + self
    }
}
