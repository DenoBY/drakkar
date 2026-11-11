import DrakkarHost
import DrakkarModel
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

    /// `http://127.0.0.1:<port>/hook`, the URL the agents' hooks post to.
    package var hookURL: String { "http://127.0.0.1:\(port)\(HookRequest.Route.hook.rawValue)" }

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
/// `POST /hook`, `POST /statusline`, `POST /copy`, `POST /reports` (an end of turn's wait for the reports of the
/// workspaces its agent created), `POST /flow?line=…` (a flow line's check, answered within the line's budget) and
/// `POST /mcp` (Drakkar's MCP server, the tools the engine answers) with the token go to the engine
/// (`HostEngine.receiveHook`); a request without the token gets 403, any other route 404. Any local process can connect, so a connection is closed after
/// ``idleTimeout`` without a byte while its request is read, at most ``connectionLimit`` are open at once besides
/// ``reportWaitLimit`` waits for reports and ``flowCheckLimit`` flow checks (more of either get 503), headers are limited to ``headerLimit`` bytes and a body to
/// ``bodyLimit``. An answer that counts only once written, such as reports, is settled by its write; a wait for
/// reports or a flow check whose connection closes first ends.
package final class HookListener: Sendable {
    /// How long a connection may stay silent.
    static let idleTimeout = TimeAmount.seconds(10)
    /// The connections open at once besides waits for reports; one more is closed at once.
    static let connectionLimit = 64
    /// The waits for reports open at once, which last hours: as many as on the Mac, apart from the hooks.
    static let reportWaitLimit = 64
    /// The flow checks answered at once, which last up to their lines' budgets: as many as on the Mac, apart from the
    /// hooks, so busy checks never take the room of status hooks.
    static let flowCheckLimit = 16
    /// The bytes of a request's headers.
    static let headerLimit = 16 * 1024
    /// The bytes of a request's body: a hook of a tool that writes a file carries the whole file, as on the Mac.
    static let bodyLimit = 32 * 1024 * 1024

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
    /// - Parameters:
    ///   - file: Where the endpoint is kept.
    ///   - logger: The daemon's log.
    ///   - serve: Queues a request with the token on a route the listener serves, at once as it is read whole, and
    ///     gives the wait for its answer: the engine reads the hooks in that order (``HookOrder``).
    /// - Returns: The listener, `nil` when no port could be had or the endpoint cannot be kept.
    package static func start(
        keptIn file: String,
        logger: Logger,
        serve: @escaping @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>
    ) async -> HookListener? {
        let kept = HookEndpoint.kept(in: file)
        let token = kept?.token ?? HookEndpoint.makeToken()
        var channel: (any Channel)?
        if let kept {
            do {
                channel = try await bind(port: kept.port, token: token, serve: serve)
            } catch {
                logger.error("The hook port \(kept.port) cannot be had again, another one is taken: \(error)")
            }
        }
        if channel == nil {
            do {
                channel = try await bind(port: 0, token: token, serve: serve)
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

    private static func bind(
        port: Int,
        token: String,
        serve: @escaping @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>
    ) async throws -> any Channel {
        let open = OpenConnections()
        let reportWaits = OpenConnections()
        let flowChecks = OpenConnections()
        let limits = decoderLimits
        return try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            // The port a daemon just let go may still have connections in TIME_WAIT.
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                // Room for every wait for reports, so that hooks always have their own.
                guard open.admit(within: connectionLimit + reportWaitLimit + flowCheckLimit) else {
                    return channel.close()
                }
                channel.closeFuture.whenComplete { _ in open.release() }
                return channel.eventLoop.makeCompletedFuture {
                    let operations = channel.pipeline.syncOperations
                    try operations.addHandler(IdleStateHandler(readTimeout: idleTimeout))
                    try operations.addHandler(HTTPResponseEncoder())
                    try operations.addHandler(ByteToMessageHandler(HTTPRequestDecoder(limitConfiguration: limits)))
                    try operations.addHandler(HTTPServerProtocolErrorHandler())
                    try operations.addHandler(
                        HookRequests(token: token, serve: serve, reportWaits: reportWaits, flowChecks: flowChecks)
                    )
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

/// Answers each request by its token and route, then closes the connection.
private final class HookRequests: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    /// The headers a request names itself with, as on the Mac.
    static let tokenHeader = HookHeader.token
    static let agentHeader = HookHeader.agent

    private let token: String
    private let serve: @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>
    /// The waits for reports open on all connections.
    private let reportWaits: OpenConnections
    /// True while this connection holds one of them.
    private var holdsReportWait = false
    /// The flow checks answered on all connections.
    private let flowChecks: OpenConnections
    /// True while this connection holds one of them.
    private var holdsFlowCheck = false
    /// The wait for the engine's answer to a request for reports or a flow check, which a closed connection cancels.
    private var answerTask: Task<Void, Never>?
    /// What the request in progress gets: a status of its own, or the engine's answer to it.
    private var outcome: Outcome?
    private var body: [UInt8] = []
    /// True once the request is read whole and handed on, until its answer is written.
    private var answering = false

    private enum Outcome {
        case status(HTTPResponseStatus)
        case serve(HookRequest.Route, agent: AgentKind, agentID: String?, flow: FlowCheckCall?)
    }

    init(
        token: String,
        serve: @escaping @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>,
        reportWaits: OpenConnections,
        flowChecks: OpenConnections
    ) {
        self.token = token
        self.serve = serve
        self.reportWaits = reportWaits
        self.flowChecks = flowChecks
    }

    func channelInactive(context: ChannelHandlerContext) {
        // The agent's hook went away: its wait for reports ends, and reports given meanwhile stay pending.
        answerTask?.cancel()
        answerTask = nil
        if holdsReportWait {
            holdsReportWait = false
            reportWaits.release()
        }
        if holdsFlowCheck {
            holdsFlowCheck = false
            flowChecks.release()
        }
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        // A request read whole waits for its answer, which a copy into an agent's copy takes minutes to give.
        if event is IdleStateHandler.IdleStateEvent, !answering {
            context.close(promise: nil)
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch Self.unwrapInboundIn(data) {
        case .head(let head):
            body = []
            outcome = outcome(of: head)
        case .body(var part):
            guard case .serve = outcome else { return }
            guard body.count + part.readableBytes <= HookListener.bodyLimit else {
                outcome = .status(.payloadTooLarge)
                body = []
                return
            }
            body += part.readBytes(length: part.readableBytes) ?? []
        case .end:
            let outcome = outcome ?? .status(.badRequest)
            self.outcome = nil
            switch outcome {
            case .status(let status):
                respond(context: context, status: status, body: [])
            case .serve(let route, let agent, let agentID, let flow):
                let request = HookRequest(route: route, agent: agent, agentID: agentID, body: body, flow: flow)
                body = []
                answer(request, context: context)
            }
        }
    }

    /// What a request with `head` gets: a status of its own for a wrong token or route, or one wait for reports or flow
    /// check too many, else the engine's answer.
    private func outcome(of head: HTTPRequestHead) -> Outcome {
        let sent = head.headers.first(name: Self.tokenHeader)
        guard sent.map({ Self.constantTimeEqual($0, token) }) == true else { return .status(.forbidden) }
        let path = String(head.uri.prefix { $0 != "?" })
        guard head.method == .POST, let route = HookRequest.Route(rawValue: path) else { return .status(.notFound) }
        if route == .reports, !holdsReportWait {
            guard reportWaits.admit(within: HookListener.reportWaitLimit) else { return .status(.serviceUnavailable) }
            holdsReportWait = true
        }
        if route == .flow, !holdsFlowCheck {
            guard flowChecks.admit(within: HookListener.flowCheckLimit) else { return .status(.serviceUnavailable) }
            holdsFlowCheck = true
        }
        let agentID = head.headers.first(name: Self.agentHeader).flatMap { $0.isEmpty ? nil : $0 }
        // Written as is by the hooks: a header of no known agent is the default agent's, as on the Mac.
        let agent = head.headers.first(name: HookHeader.agentKind).flatMap(AgentKind.init(rawValue:))
        let flow = route == .flow ? FlowCheckCall(uri: head.uri) : nil
        return .serve(route, agent: agent ?? .defaultAgent, agentID: agentID, flow: flow)
    }

    /// Hands `request`, read whole, to the engine and writes its answer once it comes, settling it by the write.
    private func answer(_ request: HookRequest, context: ChannelHandlerContext) {
        answering = true
        // Queued here, before any task starts: a later request read whole after it is read after it.
        let pending = serve(request)
        let bound = NIOLoopBound((self, context), eventLoop: context.eventLoop)
        let loop = context.eventLoop
        let task = Task {
            let answer = await pending.value(or: .empty)
            loop.execute {
                let (handler, context) = bound.value
                guard context.channel.isActive else {
                    answer.settle?(false)
                    return
                }
                handler.respond(
                    context: context,
                    status: HTTPResponseStatus(statusCode: answer.status),
                    body: answer.body,
                    contentType: answer.contentType,
                    written: answer.settle
                )
            }
        }
        if request.route == .reports || request.route == .flow { answerTask = task }
    }

    private func respond(
        context: ChannelHandlerContext,
        status: HTTPResponseStatus,
        body: [UInt8],
        contentType: String = HookAnswer.empty.contentType,
        written: (@Sendable (Bool) -> Void)? = nil
    ) {
        var headers = HTTPHeaders()
        headers.add(name: "Content-Length", value: String(body.count))
        headers.add(name: "Connection", value: "close")
        if !body.isEmpty { headers.add(name: "Content-Type", value: contentType) }
        let head = HTTPResponseHead(version: .http1_1, status: status, headers: headers)
        context.write(Self.wrapOutboundOut(.head(head)), promise: nil)
        if !body.isEmpty {
            context.write(
                Self.wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(bytes: body)))),
                promise: nil
            )
        }
        let bound = NIOLoopBound(context, eventLoop: context.eventLoop)
        context.writeAndFlush(Self.wrapOutboundOut(.end(nil))).whenComplete { result in
            if case .success = result { written?(true) } else { written?(false) }
            bound.value.close(promise: nil)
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
