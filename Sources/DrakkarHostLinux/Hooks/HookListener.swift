import DrakkarHost
import DrakkarLocalFiles
import DrakkarModel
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
        let layout = stored(file)
        guard let bytes = try? HostFolder.readOwnFile(file),
            let endpoint = layout.settlingOlder(layout.decode(Data(bytes))).content,
            (1...65535).contains(endpoint.port), endpoint.token.utf8.count == 64
        else { return nil }
        return endpoint
    }

    /// Keeps the endpoint in `file`.
    func keep(in file: String) throws(HostFolderError) {
        let layout = Self.stored(file)
        guard (try? layout.keepOlderCopy()) != nil, let json = try? layout.encode(self) else { return }
        try HostFolder.replaceFile(file, with: Array(json) + Array("\n".utf8))
    }

    /// The file's layout, read through ``HostFolder/readOwnFile(_:)`` and written through
    /// ``HostFolder/replaceFile(_:with:)``; any daemon makes a new endpoint when it reads none.
    private static func stored(_ file: String) -> VersionedFile<HookEndpoint> {
        VersionedFile(
            url: URL(filePath: file),
            versions: Versions.self,
            stamp: .implied,
            mode: 0o600,
            coding: VersionedFileCoding(pretty: false, sortedKeys: true, escapesSlashes: true),
            replacesNewer: true
        )
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }
}

/// The daemon's listener for the agents' hooks, HTTP/1 on 127.0.0.1.
///
/// `POST /hook`, `POST /statusline`, `POST /copy`, `POST /reports` (an end of turn's wait for the reports of the
/// workspaces its agent created), `POST /flow?line=…` (a flow line's check, answered within the line's budget) and
/// `POST /mcp` (Drakkar's MCP server, the tools the engine answers) with the token go to the engine
/// (`HostEngine.receiveHook`); a request without the token gets 403, any other route 404, as soon as its headers are
/// read, and its connection closes. Any local process can connect, so a request not read whole within the listener's
/// request timeout from the connection's start is closed, however steadily its bytes come; at most ``connectionLimit``
/// are open at once besides ``reportWaitLimit`` waits for reports, ``flowCheckLimit`` flow checks and ``mcpCallLimit``
/// tool calls (more of each get 503); headers are limited to ``headerLimit`` bytes and a body to ``bodyLimit``. An
/// answer that counts only once written, such as reports, is settled by its write; a wait for reports or a flow check
/// whose connection closes first ends.
package final class HookListener: Sendable {
    /// How long a request may take to arrive whole, from its connection's start: as on the Mac.
    static let requestTimeout = TimeAmount.seconds(10)
    /// The connections open at once besides waits for reports, flow checks and tool calls; one more is closed at once.
    static let connectionLimit = 64
    /// The waits for reports open at once, which last hours: as many as on the Mac, apart from the hooks.
    static let reportWaitLimit = 64
    /// The flow checks answered at once, which last up to their lines' budgets: as many as on the Mac, apart from the
    /// hooks, so busy checks never take the room of status hooks.
    static let flowCheckLimit = 16
    /// The calls of Drakkar's MCP tools answered at once, which a workspace's creation keeps for minutes: apart from
    /// the hooks, so long calls never take the room of status hooks.
    static let mcpCallLimit = 16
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
    ///   - log: The daemon's log.
    ///   - requestTimeout: How long a request may take to arrive whole, from its connection's start.
    ///   - serve: Queues a request with the token on a route the listener serves, at once as it is read whole, and
    ///     gives the wait for its answer: the engine reads the hooks in that order (``HookOrder``).
    /// - Returns: The listener, `nil` when no port could be had or the endpoint cannot be kept.
    package static func start(
        keptIn file: String,
        log: DrakkarLog,
        requestTimeout: TimeAmount = requestTimeout,
        serve: @escaping @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>
    ) async -> HookListener? {
        let kept = HookEndpoint.kept(in: file)
        let token = kept?.token ?? HookEndpoint.makeToken()
        let settings = Settings(token: token, requestTimeout: requestTimeout)
        var channel: (any Channel)?
        if let kept {
            do {
                channel = try await bind(port: kept.port, settings: settings, serve: serve)
            } catch {
                log.error("The hook port \(kept.port) cannot be had again, another one is taken", error: error)
            }
        }
        if channel == nil {
            do {
                channel = try await bind(port: 0, settings: settings, serve: serve)
            } catch {
                log.error("The hook listener cannot listen on 127.0.0.1", error: error)
                return nil
            }
        }
        guard let channel, let port = channel.localAddress?.port else {
            log.error("The hook listener has no port.")
            return nil
        }
        let endpoint = HookEndpoint(port: port, token: token)
        if endpoint != kept {
            do {
                try endpoint.keep(in: file)
            } catch {
                log.error("The hook endpoint cannot be kept", error: error)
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

    /// What every connection of a listener answers by.
    struct Settings {
        let token: String
        let requestTimeout: TimeAmount
    }

    private static func bind(
        port: Int,
        settings: Settings,
        serve: @escaping @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>
    ) async throws -> any Channel {
        let open = OpenConnections()
        let held = HeldSlots()
        let limits = decoderLimits
        // One loop: two loops setting up the HTTP handlers at once race in the Swift runtime's metadata and crash.
        return try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton.next())
            // The port a daemon just let go may still have connections in TIME_WAIT.
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                // Room for every wait for reports, flow check and tool call, so that hooks always have their own.
                guard open.admit(within: connectionLimit + reportWaitLimit + flowCheckLimit + mcpCallLimit) else {
                    return channel.close()
                }
                channel.closeFuture.whenComplete { _ in open.release() }
                return channel.eventLoop.makeCompletedFuture {
                    let operations = channel.pipeline.syncOperations
                    try operations.addHandler(HTTPResponseEncoder())
                    try operations.addHandler(ByteToMessageHandler(HTTPRequestDecoder(limitConfiguration: limits)))
                    try operations.addHandler(HTTPServerProtocolErrorHandler())
                    try operations.addHandler(HookRequests(settings: settings, serve: serve, held: held))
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

/// The long requests a listener answers at once, each route's apart from the hooks and from the others.
private final class HeldSlots: Sendable {
    private let reportWaits = OpenConnections()
    private let flowChecks = OpenConnections()
    private let mcpCalls = OpenConnections()

    /// The slots of the requests on `route` and how many there are.
    ///
    /// A route whose requests are short has none.
    func slots(of route: HookRequest.Route) -> (open: OpenConnections, limit: Int)? {
        switch route {
        case .reports: (reportWaits, HookListener.reportWaitLimit)
        case .flow: (flowChecks, HookListener.flowCheckLimit)
        case .mcp: (mcpCalls, HookListener.mcpCallLimit)
        case .hook, .statusLine, .copy: nil
        }
    }
}

/// Answers a connection's one request by its token and route, then closes the connection.
private final class HookRequests: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    /// The headers a request names itself with, as on the Mac.
    static let tokenHeader = HookHeader.token
    static let agentHeader = HookHeader.agent

    private let settings: HookListener.Settings
    private let serve: @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>
    /// The slots of long requests on all connections.
    private let held: HeldSlots
    /// The slot this connection holds while its request is a long one.
    private var holding: OpenConnections?
    /// The wait for the engine's answer to a request for reports or a flow check, which a closed connection cancels.
    private var answerTask: Task<Void, Never>?
    /// The end of the time the request has to arrive whole.
    private var deadline: Scheduled<Void>?
    /// The request in progress, which the engine is to answer, while its body is read.
    private var reading: Reading?
    private var body: [UInt8] = []
    /// True once the request is answered with a status of its own or handed on: nothing more is read.
    private var done = false
    /// True once the request is read whole and handed on, until its answer is written.
    private var answering = false

    /// A request with the token on a route the listener serves.
    private struct Reading {
        let route: HookRequest.Route
        let agent: AgentKind
        let agentID: String?
        let flow: FlowCheckCall?
    }

    init(
        settings: HookListener.Settings,
        serve: @escaping @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>,
        held: HeldSlots
    ) {
        self.settings = settings
        self.serve = serve
        self.held = held
    }

    func channelActive(context: ChannelHandlerContext) {
        // A request is read whole within the time however steadily its bytes come, so that a slow sender does not
        // keep the slots of the agents' hooks; a request read whole waits for its answer, which a copy into an
        // agent's copy takes minutes to give.
        let bound = NIOLoopBound((self, context), eventLoop: context.eventLoop)
        deadline = context.eventLoop.scheduleTask(in: settings.requestTimeout) {
            let (handler, context) = bound.value
            if !handler.answering { context.close(promise: nil) }
        }
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        // The agent's hook went away: its wait for reports ends, and reports given meanwhile stay pending.
        deadline?.cancel()
        deadline = nil
        answerTask?.cancel()
        answerTask = nil
        holding?.release()
        holding = nil
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !done else { return }
        switch Self.unwrapInboundIn(data) {
        case .head(let head):
            body = []
            switch outcome(of: head) {
            case .success(let request): reading = request
            case .failure(let refusal): refuse(refusal.status, context: context)
            }
        case .body(var part):
            guard reading != nil else { return }
            guard body.count + part.readableBytes <= HookListener.bodyLimit else {
                refuse(.payloadTooLarge, context: context)
                return
            }
            body += part.readBytes(length: part.readableBytes) ?? []
        case .end:
            guard let reading else {
                refuse(.badRequest, context: context)
                return
            }
            let request = HookRequest(
                route: reading.route,
                agent: reading.agent,
                agentID: reading.agentID,
                body: body,
                flow: reading.flow
            )
            self.reading = nil
            body = []
            done = true
            answer(request, context: context)
        }
    }

    /// Why a request gets a status of its own.
    private struct Refusal: Error {
        let status: HTTPResponseStatus
    }

    /// What a request with `head` gets: a status of its own for a wrong token or route, or one long request of its
    /// route too many, else the engine's answer.
    private func outcome(of head: HTTPRequestHead) -> Result<Reading, Refusal> {
        let sent = head.headers.first(name: Self.tokenHeader)
        guard sent.map({ Self.constantTimeEqual($0, settings.token) }) == true else {
            return .failure(Refusal(status: .forbidden))
        }
        let path = String(head.uri.prefix { $0 != "?" })
        guard head.method == .POST, let route = HookRequest.Route(rawValue: path) else {
            return .failure(Refusal(status: .notFound))
        }
        if let slots = held.slots(of: route) {
            guard slots.open.admit(within: slots.limit) else { return .failure(Refusal(status: .serviceUnavailable)) }
            holding = slots.open
        }
        let agentID = head.headers.first(name: Self.agentHeader).flatMap { $0.isEmpty ? nil : $0 }
        // Written as is by the hooks: a header of no known agent is the default agent's, as on the Mac.
        let agent = head.headers.first(name: HookHeader.agentKind).flatMap(AgentKind.init(rawValue:))
        let flow = route == .flow ? FlowCheckCall(uri: head.uri) : nil
        return .success(Reading(route: route, agent: agent ?? .defaultAgent, agentID: agentID, flow: flow))
    }

    /// Answers the request with `status` at once, reads nothing more of it, and closes the connection.
    private func refuse(_ status: HTTPResponseStatus, context: ChannelHandlerContext) {
        done = true
        reading = nil
        body = []
        respond(context: context, status: status, body: [])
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
