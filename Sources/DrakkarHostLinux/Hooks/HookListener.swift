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
    package var hookURL: String { "http://127.0.0.1:\(port)\(HookRoute.hook.rawValue)" }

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
    static func stored(_ file: String) -> VersionedFile<HookEndpoint> {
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
/// A request reads its head through ``HookGate`` with ``HookRoute/withoutShim`` and holds a slot of ``HookSlots``;
/// admitted, it goes to the engine (`HostEngine.receiveHook`) once read whole. A refusal is answered as soon as the
/// head is read, and its connection closes. Any local process can connect, so a request not read whole within
/// ``HookLimits/requestTimeout`` from the connection's start is closed, however steadily its bytes come. An answer that
/// counts only once written, such as reports, is settled by its write; a wait for reports or a flow check whose
/// connection closes first ends.
package final class HookListener: Sendable {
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
    ///   - log: The daemon's log, which tells the requests refused for their token.
    ///   - limits: The connections of each pool, the sizes of a request and the time it may take to arrive.
    ///   - serve: Queues a request with the token on a route the listener serves, at once as it is read whole, and
    ///     gives the wait for its answer: the engine reads the hooks in that order (``HookOrder``).
    /// - Returns: The listener, `nil` when no port could be had or the endpoint cannot be kept.
    package static func start(
        keptIn file: String,
        log: DrakkarLog,
        limits: HookLimits = .standard,
        serve: @escaping @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>
    ) async -> HookListener? {
        let kept = HookEndpoint.kept(in: file)
        let token = kept?.token ?? HookEndpoint.makeToken()
        let settings = Settings(
            gate: HookGate(token: token, routes: HookRoute.withoutShim),
            limits: limits,
            log: log
        )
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

    /// What the request decoder takes: a head of at most the bytes and fields of `limits`.
    private static func decoderLimits(_ limits: HookLimits) -> NIOHTTPDecoderLimitConfiguration {
        var decoder = NIOHTTPDecoderLimitConfiguration()
        decoder.maxHeaderFieldSize = limits.headBytes
        decoder.maxHeaderListSize = limits.headBytes
        decoder.maxHeaderFieldCount = limits.headerFields
        return decoder
    }

    /// What every connection of a listener answers by.
    struct Settings {
        let gate: HookGate
        let limits: HookLimits
        let log: DrakkarLog
    }

    private static func bind(
        port: Int,
        settings: Settings,
        serve: @escaping @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>
    ) async throws -> any Channel {
        let slots = HookSlots(limits: settings.limits)
        let decoder = decoderLimits(settings.limits)
        // One loop: two loops setting up the HTTP handlers at once race in the Swift runtime's metadata and crash.
        return try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton.next())
            // The port a daemon just let go may still have connections in TIME_WAIT.
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                guard let slot = slots.admit() else { return channel.close() }
                channel.closeFuture.whenComplete { _ in slot.release() }
                return channel.eventLoop.makeCompletedFuture {
                    let operations = channel.pipeline.syncOperations
                    try operations.addHandler(HTTPResponseEncoder())
                    try operations.addHandler(ByteToMessageHandler(HTTPRequestDecoder(limitConfiguration: decoder)))
                    try operations.addHandler(HookRequests(settings: settings, serve: serve, slot: slot))
                }
            }
            .bind(host: "127.0.0.1", port: port)
            .get()
    }
}

/// Answers a connection's one request by its token and route, then closes the connection.
private final class HookRequests: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let settings: HookListener.Settings
    private let serve: @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>
    /// The connection's slot, moved to its route's pool once the head is admitted; the channel's close gives it back.
    private let slot: HookSlot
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

    /// A request the gate admitted.
    private struct Reading {
        let admission: HookAdmission
        let flow: FlowCheckCall?
    }

    init(
        settings: HookListener.Settings,
        serve: @escaping @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer>,
        slot: HookSlot
    ) {
        self.settings = settings
        self.serve = serve
        self.slot = slot
    }

    func channelActive(context: ChannelHandlerContext) {
        // A request is read whole within the time however steadily its bytes come, so that a slow sender does not
        // keep the slots of the agents' hooks; a request read whole waits for its answer, which a copy into an
        // agent's copy takes minutes to give.
        let bound = NIOLoopBound((self, context), eventLoop: context.eventLoop)
        let timeout = TimeAmount.nanoseconds(Self.nanoseconds(settings.limits.requestTimeout))
        deadline = context.eventLoop.scheduleTask(in: timeout) {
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
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !done else { return }
        switch Self.unwrapInboundIn(data) {
        case .head(let head):
            body = []
            reading = admit(head, context: context)
        case .body(var part):
            guard reading != nil else { return }
            guard body.count + part.readableBytes <= settings.limits.bodyBytes else {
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
                route: reading.admission.route,
                agent: reading.admission.agent,
                agentID: reading.admission.agentID,
                body: body,
                flow: reading.flow
            )
            self.reading = nil
            body = []
            done = true
            answer(request, context: context)
        }
    }

    /// A broken head gets 400, one over the decoder's limits 431, and the connection closes.
    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        guard let error = error as? HTTPParserError, !done else {
            context.close(promise: nil)
            return
        }
        refuse(error == .headerOverflow ? .headersTooLarge : .badRequest, context: context)
    }

    /// The request `head` begins, its slot moved to its route's pool; `nil` once it is refused, by the gate or as
    /// one request of its pool too many.
    private func admit(_ head: HTTPRequestHead, context: ChannelHandlerContext) -> Reading? {
        let checked = settings.gate.check(method: head.method.rawValue, target: head.uri) {
            head.headers.first(name: $0)
        }
        switch checked {
        case .failure(let refusal):
            if let message = refusal.logMessage { settings.log.error(message) }
            refuse(refusal.status, context: context)
            return nil
        case .success(let admission):
            guard slot.move(to: admission.pool) else {
                refuse(.serviceUnavailable, context: context)
                return nil
            }
            let flow = admission.route == .flow ? FlowCheckCall(uri: head.uri) : nil
            return Reading(admission: admission, flow: flow)
        }
    }

    /// Answers the request with `status` at once, reads nothing more of it, and closes the connection.
    private func refuse(_ status: HookStatus, context: ChannelHandlerContext) {
        done = true
        reading = nil
        body = []
        var headers = HTTPHeaders()
        if let allow = status.allow { headers.add(name: "Allow", value: allow) }
        respond(
            context: context,
            status: HTTPResponseStatus(statusCode: status.code, reasonPhrase: status.reason),
            headers: headers,
            body: []
        )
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
        headers: HTTPHeaders = HTTPHeaders(),
        body: [UInt8],
        contentType: String = HookAnswer.empty.contentType,
        written: (@Sendable (Bool) -> Void)? = nil
    ) {
        var headers = headers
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

    private static func nanoseconds(_ duration: Duration) -> Int64 {
        let (seconds, attoseconds) = duration.components
        return seconds * 1_000_000_000 + attoseconds / 1_000_000_000
    }
}

extension String {
    fileprivate func leftPadded(to length: Int) -> String {
        String(repeating: "0", count: max(0, length - count)) + self
    }
}
