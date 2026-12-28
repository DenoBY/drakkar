import Crypto
import DrakkarLink
import DrakkarModel
import NIOCore
import NIOPosix
import NIOSSL
import NIOTLS
import NIOWebSocket

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct RelayDial: Sendable {
    private static let largestMessage = 64 * 1024
    private static let mostFragments = 1024

    let address: RelayAddress
    let room: RoomNumber
    let proxy: AgentProxy?
    let roots: String?
    /// Of each step: one that connects and then says nothing would otherwise hold the dial for good.
    var limit: TimeAmount = .seconds(15)
    var pulse = RelayPulse.Timing()

    func open() async throws(RelayDialFailure) -> any RelaySocket {
        do {
            return try await dial()
        } catch {
            throw Task.isCancelled ? .cancelled : Self.failure(error)
        }
    }

    private func dial() async throws -> any RelaySocket {
        let tunnel = proxy?.parts
        let tls = address.isSecure || tunnel?.scheme == "https" ? try context() : nil
        let host = tunnel.map { $0.host.trimmingBrackets } ?? address.host
        let cable = try await connect(to: host, port: tunnel.flatMap { Int($0.portInUse) } ?? address.port)
        do {
            if let proxy, let tunnel {
                if tunnel.scheme == "https", let tls { try await encrypt(cable, tls, host: host) }
                try await openTunnel(cable, through: proxy)
            }
            if address.isSecure, let tls { try await encrypt(cable, tls, host: address.host) }
            return try await upgrade(cable)
        } catch {
            cable.cut()
            throw error
        }
    }

    private func context() throws -> NIOSSLContext {
        guard let roots else { throw RelayDialFailure.noRootCertificates }
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.minimumTLSVersion = .tlsv12
        configuration.applicationProtocols = ["http/1.1"]
        configuration.trustRoots = .file(roots)
        do {
            return try NIOSSLContext(configuration: configuration)
        } catch {
            throw RelayDialFailure.noRootCertificates
        }
    }

    private struct Cable: Sendable {
        let channel: any Channel
        let cutter: NIOLoopBound<SocketCutter>

        func cut() {
            channel.eventLoop.execute { cutter.value.cut() }
        }
    }

    private func connect(to host: String, port: Int) async throws -> Cable {
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let connected = loop.makePromise(of: Cable.self)
        let connecting = ClientBootstrap(group: loop)
            .connectTimeout(limit)
            .channelOption(.tcpOption(.tcp_nodelay), value: 1)
            .connect(host: host, port: port)
            .flatMapThrowing { channel in
                let cutter = SocketCutter()
                try channel.pipeline.syncOperations.addHandler(cutter)
                return Cable(channel: channel, cutter: NIOLoopBound(cutter, eventLoop: channel.eventLoop))
            }
        connecting.cascade(to: connected)
        return try await withTaskCancellationHandler {
            try await connected.futureResult.get()
        } onCancel: {
            connected.fail(CancellationError())
            connecting.whenSuccess { $0.cut() }
        }
    }

    private func step<Value: Sendable>(
        on cable: Cable,
        _ start: @escaping @Sendable () throws -> EventLoopFuture<Value>
    ) async throws -> Value {
        let loop = cable.channel.eventLoop
        let done = loop.makePromise(of: Value.self)
        let late = loop.scheduleTask(in: limit) { done.fail(RelayDialFailure.timedOut) }
        loop.execute {
            guard cable.channel.isActive else { return done.fail(ChannelError.eof) }
            do { try start().cascade(to: done) } catch { done.fail(error) }
            cable.channel.closeFuture.whenComplete { _ in done.fail(ChannelError.eof) }
        }
        defer { late.cancel() }
        return try await withTaskCancellationHandler {
            try await done.futureResult.get()
        } onCancel: {
            done.fail(CancellationError())
        }
    }

    private func encrypt(_ cable: Cable, _ tls: NIOSSLContext, host: String) async throws {
        let channel = cable.channel
        try await step(on: cable) {
            // SNI takes no address: such a certificate is then checked for the address of the socket.
            let isAddress = (try? SocketAddress(ipAddress: host, port: 0)) != nil
            let client = try NIOSSLClientHandler(context: tls, serverHostname: isAddress ? nil : host)
            // After what can throw: NIO stops the process over a promise nobody keeps.
            let agreed = channel.eventLoop.makePromise(of: Void.self)
            try channel.pipeline.syncOperations.addHandlers([client, TLSAgreement(agreed)])
            return agreed.futureResult
        }
    }

    private func openTunnel(_ cable: Cable, through proxy: AgentProxy) async throws {
        let channel = cable.channel
        let target = "\(address.host):\(address.port)"
        let credentials = proxy.credentials.map { user, password in
            "Proxy-Authorization: Basic \(Data("\(user):\(password)".utf8).base64EncodedString())\r\n"
        }
        try await step(on: cable) {
            let opened = channel.eventLoop.makePromise(of: Void.self)
            let exchange = HeadExchange(
                "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\(credentials ?? "")\r\n",
                orElse: .proxyRefused(status: nil),
                done: opened
            ) { head in
                guard (200..<300).contains(head.status) else {
                    throw RelayDialFailure.proxyRefused(status: head.status)
                }
            }
            try channel.pipeline.syncOperations.addHandler(exchange)
            return opened.futureResult
        }
    }

    private func upgrade(_ cable: Cable) async throws -> NIORelaySocket {
        let channel = cable.channel
        let (incoming, arrivals) = AsyncStream.makeStream(of: RelaySocketEvent.self)
        let key = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
        let request = [
            "GET \(address.path(to: room)) HTTP/1.1", "Host: \(address.host)", "User-Agent: drakkar-host",
            "Upgrade: websocket", "Connection: Upgrade", "Sec-WebSocket-Key: \(key)", "Sec-WebSocket-Version: 13",
        ]
        let frames = try await step(on: cable) {
            let upgraded = channel.eventLoop.makePromise(of: NIOLoopBound<RelayFrames>.self)
            let exchange = HeadExchange(
                request.joined(separator: "\r\n") + "\r\n\r\n",
                orElse: .unreachable,
                done: upgraded
            ) { head in
                guard head.status == 101 else {
                    throw RelayDialFailure.notUpgraded(status: head.status, retryAfterHeader: head["retry-after"])
                }
                guard head["sec-websocket-accept"] == Self.answer(to: key) else { throw RelayDialFailure.unreachable }
                let frames = RelayFrames(arrivals: arrivals, cutter: cable.cutter.value)
                try channel.pipeline.syncOperations.addHandlers([
                    WebSocketFrameEncoder(),
                    ByteToMessageHandler(WebSocketFrameDecoder(maxFrameSize: Self.largestMessage)),
                    NIOWebSocketFrameAggregator(
                        minNonFinalFragmentSize: 0,
                        maxAccumulatedFrameCount: Self.mostFragments,
                        maxAccumulatedFrameSize: Self.largestMessage
                    ),
                    frames,
                ])
                return NIOLoopBound(frames, eventLoop: channel.eventLoop)
            }
            try channel.pipeline.syncOperations.addHandler(exchange)
            return upgraded.futureResult
        }
        return NIORelaySocket(incoming: incoming, channel: channel, frames: frames, pulse: pulse)
    }

    private static func answer(to key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        return Data(digest).base64EncodedString()
    }

    private static func failure(_ error: any Error) -> RelayDialFailure {
        switch error {
        case let failure as RelayDialFailure: failure
        case NIOSSLError.handshakeFailed(.sslError([.eofDuringHandshake])), NIOSSLError.uncleanShutdown: .unreachable
        case is NIOSSLError, is NIOSSLExtraError, is BoringSSLError: .notTrusted
        case ChannelError.connectTimeout: .timedOut
        default: .unreachable
        }
    }
}

/// Without it a refused certificate reads as an error of the HTTP upgrade.
private final class TLSAgreement: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private let agreed: EventLoopPromise<Void>

    init(_ agreed: EventLoopPromise<Void>) {
        self.agreed = agreed
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case .handshakeCompleted = event as? TLSUserEvent { agreed.succeed() }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        agreed.fail(error)
        context.fireErrorCaught(error)
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        agreed.fail(ChannelError.eof)
    }
}

extension String {
    fileprivate var trimmingBrackets: String {
        hasPrefix("[") && hasSuffix("]") ? String(dropFirst().dropLast()) : self
    }
}
