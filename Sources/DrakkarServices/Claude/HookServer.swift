import DrakkarCore
import Foundation
import Network
import Synchronization
import os

/// Text added to Claude's context when a session or a subagent starts in the pane `agentID`; `nil`
/// adds nothing. `event` is `.sessionStart` or `.subagentStart`.
package typealias SessionContextProvider = @Sendable (_ agentID: String, _ event: HookEvent.Name) async -> String?

/// Takes what Claude Code passed to the status line of the pane `agentID` (`nil` when the request
/// named none) and returns Drakkar's line for it, ANSI colours included.
package typealias StatusLineProvider = @Sendable (_ agentID: String?, _ status: ClaudeStatusLine) async -> String

/// Receives Claude Code hook events from the agents Drakkar started.
package protocol HookServer: Sendable {
    /// Events in arrival order; one consumer.
    var events: AsyncStream<HookEvent> { get }

    /// Starts listening, or returns the endpoint when already listening.
    ///
    /// When the listener fails later, the next call binds a new port: write the hook settings
    /// again with the endpoint it returns.
    ///
    /// - Returns: The URL and token to put into the hook settings and the agents' environment.
    /// - Throws: `HookServerError.listenFailed`.
    func start() async throws(HookServerError) -> HookEndpoint

    /// Stops listening for good; `events` ends, and the server cannot be started again.
    func stop() async

    /// Sets where the context of a starting session comes from.
    ///
    /// Only replies to `SessionStart` carry it; every other event still gets an empty reply.
    func provideSessionContext(_ provider: @escaping SessionContextProvider) async

    /// Sets who answers the MCP tools at `HookEndpoint.mcpURL`; until then calls say to wait.
    func provideMCPTools(_ handler: any MCPToolHandler) async

    /// Sets who takes the status line input `StatusLineScript` posts and renders the line; until then
    /// the reply is empty.
    func provideStatusLine(_ provider: @escaping StatusLineProvider) async
}

/// Why the hook server is not running.
package enum HookServerError: Error, Sendable, Hashable {
    case listenFailed(reason: String)
}

/// `HookServer` on HTTP over TCP on 127.0.0.1, at a port the system picks.
///
/// A request is accepted only with the token in `X-Drakkar-Token`, so other local processes cannot
/// fake agent status or call tools. `POST /hook` takes hook events: every one gets an empty reply,
/// Drakkar watches and never decides, except `SessionStart`: its reply may carry context for
/// Claude, such as the other repositories of a linked workspace. `POST /mcp` is Drakkar's MCP
/// server (Streamable HTTP, plain JSON replies, no session); `GET /mcp` gets 405, as there is no
/// stream of server messages. `POST /statusline` takes the status line input of an agent and answers
/// with Drakkar's line as plain text.
package actor LocalHookServer: HookServer {
    private static let log = Logger(subsystem: "dev.drakkar", category: "hooks")

    package nonisolated let events: AsyncStream<HookEvent>
    private let continuation: AsyncStream<HookEvent>.Continuation
    private let token: String
    private let slots: ConnectionSlots
    private let contexts = SessionContextSource()
    private let mcpTools = MCPToolSource()
    private let statusLines = StatusLineSource()
    private let version: String
    private let queue = DispatchQueue(label: "dev.drakkar.hooks")
    private var listener: NWListener?
    private var endpoint: HookEndpoint?
    private var stopped = false

    /// Creates a stopped server.
    ///
    /// - Parameters:
    ///   - token: Secret the requests must carry; a fresh random one by default.
    ///   - maxConnections: Connections served at once; more are closed as they arrive.
    ///   - version: Drakkar's version, which the MCP server reports.
    package init(token: String = LocalHookServer.makeToken(), maxConnections: Int = 32, version: String = "0.0.0") {
        self.token = token
        self.version = version
        slots = ConnectionSlots(limit: maxConnections)
        (events, continuation) = AsyncStream.makeStream(of: HookEvent.self, bufferingPolicy: .bufferingNewest(1024))
    }

    deinit {
        listener?.cancel()
        continuation.finish()
    }

    /// Connections being served now.
    nonisolated var openConnections: Int {
        slots.count
    }

    /// A random 32-byte token in hex.
    package static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    package func start() async throws(HookServerError) -> HookEndpoint {
        // `events` has ended; a restarted server would accept requests and drop every event.
        precondition(!stopped, "LocalHookServer cannot start after stop(); create a new server")
        if let endpoint {
            return endpoint
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw .listenFailed(reason: error.localizedDescription)
        }
        let handler = RequestHandler(
            token: token,
            continuation: continuation,
            contexts: contexts,
            statusLines: statusLines,
            mcp: MCPResponder(tools: mcpTools, serverVersion: version)
        )
        let queue = self.queue
        let slots = self.slots
        listener.newConnectionHandler = { connection in
            guard slots.acquire() else {
                connection.cancel()
                return
            }
            HookConnection(connection: connection, handler: handler, slots: slots).start(on: queue)
        }
        let port = try await Self.waitUntilReady(listener, on: queue)
        // Re-check after await: a concurrent start() or a stop() may have run meanwhile.
        if stopped || endpoint != nil {
            listener.cancel()
            if let endpoint {
                return endpoint
            }
            throw .listenFailed(reason: "stopped")
        }
        guard let url = URL(string: "http://127.0.0.1:\(port)\(Route.hook.rawValue)") else {
            listener.cancel()
            throw .listenFailed(reason: "no URL for port \(port)")
        }
        let id = ObjectIdentifier(listener)
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                Task { await self?.listenerFailed(id, reason: error.localizedDescription) }
            }
        }
        let endpoint = HookEndpoint(url: url, token: token)
        self.listener = listener
        self.endpoint = endpoint
        Self.log.info("Hook server listening on port \(port, privacy: .public)")
        return endpoint
    }

    package func provideSessionContext(_ provider: @escaping SessionContextProvider) {
        contexts.set(provider)
    }

    package func provideMCPTools(_ handler: any MCPToolHandler) {
        mcpTools.set(handler)
    }

    package func provideStatusLine(_ provider: @escaping StatusLineProvider) {
        statusLines.set(provider)
    }

    package func stop() {
        stopped = true
        listener?.cancel()
        listener = nil
        endpoint = nil
        continuation.finish()
    }

    /// Forgets a listener that failed after it was ready, so the next `start()` binds again.
    private func listenerFailed(_ id: ObjectIdentifier, reason: String) {
        guard let listener, ObjectIdentifier(listener) == id else { return }
        Self.log.fault("Hook server stopped listening: \(reason, privacy: .public)")
        listener.cancel()
        self.listener = nil
        endpoint = nil
    }

    /// Starts `listener` and returns its port once it is ready.
    private static func waitUntilReady(_ listener: NWListener, on queue: DispatchQueue) async throws(HookServerError)
        -> UInt16
    {
        let result: Result<UInt16, HookServerError> = await withCheckedContinuation { continuation in
            let resumed = Mutex(false)
            let finish = { @Sendable (result: Result<UInt16, HookServerError>) in
                let first = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first {
                    continuation.resume(returning: result)
                }
            }
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    if let port = listener?.port?.rawValue {
                        finish(.success(port))
                    } else {
                        finish(.failure(.listenFailed(reason: "no port")))
                    }
                case .failed(let error), .waiting(let error):
                    listener?.cancel()
                    finish(.failure(.listenFailed(reason: error.localizedDescription)))
                case .cancelled:
                    finish(.failure(.listenFailed(reason: "cancelled")))
                case .setup:
                    break
                @unknown default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return try result.get()
    }
}

/// The paths the server answers.
enum Route: String, Sendable {
    case hook = "/hook"
    case mcp = "/mcp"
    case statusLine = "/statusline"

    /// The route of a request target, the query left out; `nil` for any other path.
    init?(target: String) {
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        self.init(rawValue: String(path))
    }
}

/// Checks a request and turns it into a hook event or an MCP message.
struct RequestHandler: Sendable {
    private static let log = Logger(subsystem: "dev.drakkar", category: "hooks")

    let token: String
    let continuation: AsyncStream<HookEvent>.Continuation
    let contexts: SessionContextSource
    let statusLines: StatusLineSource
    let mcp: MCPResponder

    /// What to answer a request with.
    enum Reply: Sendable, Hashable {
        case status(HTTPStatus)
        /// A session or subagent started in the pane `agentID` (`event` is `.sessionStart` or
        /// `.subagentStart`); the reply may carry context for it.
        case sessionStart(agentID: String, event: HookEvent.Name)
        /// An MCP message; ``MCPResponder`` answers it, which may take as long as creating worktrees.
        case mcp(HTTPRequest)
        /// The status line input of the pane `agentID`; the reply is Drakkar's line.
        case statusLine(agentID: String?, status: ClaudeStatusLine)
    }

    /// Refuses a request by its head, before its body is read.
    ///
    /// - Returns: The status to answer with, `nil` when the body may be read.
    func check(_ head: HTTPHead) -> HTTPStatus? {
        guard Route(target: head.path) != nil else { return .notFound }
        guard let sent = head.header(HookSettings.tokenHeader), Self.constantTimeEqual(sent, token) else {
            Self.log.error("Hook request without a valid token refused")
            return .unauthorized
        }
        guard head.method == "POST" else { return .methodNotAllowed }
        return nil
    }

    /// Publishes the event in a request that passed `check(_:)` and returns what to answer with.
    func handle(_ request: HTTPRequest) -> Reply {
        let route = Route(target: request.head.path)
        if route == .mcp {
            return .mcp(request)
        }
        let agent = request.header(HookSettings.agentHeader).flatMap { $0.isEmpty ? nil : $0 }
        if route == .statusLine {
            guard let status = try? ClaudeStatusLine(json: request.body) else { return .status(.badRequest) }
            return .statusLine(agentID: agent, status: status)
        }
        do {
            let event = try HookEvent(json: request.body, agentID: agent)
            continuation.yield(event)
            if let agent, contexts.isSet {
                switch event.name {
                case .sessionStart, .subagentStart: return .sessionStart(agentID: agent, event: event.name)
                default: break
                }
            }
            return .status(.ok)
        } catch {
            Self.log.error("Unreadable hook event: \(String(describing: error), privacy: .public)")
            return .status(.badRequest)
        }
    }

    /// The reply to a `SessionStart` or `SubagentStart` in the pane `agentID`: the context as the
    /// hook's JSON output, or an empty reply when there is none.
    func sessionStartResponse(agentID: String, event: HookEvent.Name = .sessionStart) async -> Data {
        guard let context = await contexts.context(for: agentID, event: event), !context.isEmpty else {
            return HTTPStatus.ok.response
        }
        let name = event == .subagentStart ? "SubagentStart" : "SessionStart"
        return HTTPStatus.ok.response(json: Self.sessionStartOutput(context, hookEventName: name))
    }

    /// The JSON output of a `SessionStart` or `SubagentStart` command hook that adds `context`
    /// before the first prompt.
    static func sessionStartOutput(_ context: String, hookEventName: String = "SessionStart") -> Data {
        let output = SessionStartOutput(
            hookSpecificOutput: .init(hookEventName: hookEventName, additionalContext: context)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Only strings: encoding cannot fail.
        return (try? encoder.encode(output)) ?? Data()
    }

    private struct SessionStartOutput: Encodable {
        struct Specific: Encodable {
            let hookEventName: String
            let additionalContext: String
        }

        let hookSpecificOutput: Specific
    }

    /// Compares without stopping at the first difference, so timing does not reveal the token.
    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// The status line provider, set once the app store is ready and read by every connection.
final class StatusLineSource: Sendable {
    private let provider = Mutex<StatusLineProvider?>(nil)

    func set(_ provider: @escaping StatusLineProvider) {
        self.provider.withLock { $0 = provider }
    }

    /// Drakkar's line for `status` as a plain-text reply; empty until a provider is set.
    func response(agentID: String?, status: ClaudeStatusLine) async -> Data {
        guard let provider = provider.withLock({ $0 }) else { return HTTPStatus.ok.response }
        return HTTPStatus.ok.response(text: await provider(agentID, status))
    }
}

/// The provider of session context, set once the app store is ready and read by every connection.
final class SessionContextSource: Sendable {
    private let provider = Mutex<SessionContextProvider?>(nil)

    func set(_ provider: @escaping SessionContextProvider) {
        self.provider.withLock { $0 = provider }
    }

    var isSet: Bool {
        provider.withLock { $0 != nil }
    }

    func context(for agentID: String, event: HookEvent.Name) async -> String? {
        guard let provider = provider.withLock({ $0 }) else { return nil }
        return await provider(agentID, event)
    }
}

/// Counts open connections against a limit, so a flood of idle ones cannot pile up.
final class ConnectionSlots: Sendable {
    private let limit: Int
    private let open = Mutex(0)

    init(limit: Int) {
        self.limit = limit
    }

    var count: Int {
        open.withLock { $0 }
    }

    /// Takes a slot, `false` when all are taken.
    func acquire() -> Bool {
        open.withLock { open in
            guard open < limit else { return false }
            open += 1
            return true
        }
    }

    func release() {
        open.withLock { $0 -= 1 }
    }
}

/// One accepted connection: reads a request, answers, closes.
private final class HookConnection: Sendable {
    /// A request that is not read in full this long after the connection opened is dropped; so is
    /// a hook's reply that is not sent by then.
    private static let requestTimeout = DispatchTimeInterval.seconds(10)
    /// How long a read MCP request may take to answer: `create_workspaces` adds worktrees.
    private static let toolTimeout = DispatchTimeInterval.seconds(120)
    private static let readSize = 64 * 1024

    private let connection: NWConnection
    private let handler: RequestHandler
    private let slots: ConnectionSlots
    private let reader: Mutex<HTTPRequestReader>
    /// Set once an MCP request is read, so the request timeout leaves its answer to `toolTimeout`.
    private let answeringTool = Mutex(false)

    init(connection: NWConnection, handler: RequestHandler, slots: ConnectionSlots) {
        self.connection = connection
        self.handler = handler
        self.slots = slots
        reader = Mutex(HTTPRequestReader(check: handler.check))
    }

    func start(on queue: DispatchQueue) {
        let slots = self.slots
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .waiting:
                self?.connection.cancel()
            case .cancelled:
                // Delivered once per connection, whatever ended it.
                slots.release()
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.requestTimeout) { [weak self] in
            guard let self, !self.answeringTool.withLock({ $0 }) else { return }
            self.connection.cancel()
        }
        receive(on: queue)
    }

    private func receive(on queue: DispatchQueue) {
        // The pending receive keeps this object alive until the request is read or the connection ends.
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                switch self.reader.withLock({ $0.append(data) }) {
                case .incomplete:
                    break
                case .complete(let request):
                    switch self.handler.handle(request) {
                    case .status(let status):
                        self.respond(status.response)
                    case .sessionStart(let agentID, let event):
                        let handler = self.handler
                        Task {
                            let reply = await handler.sessionStartResponse(agentID: agentID, event: event)
                            self.respond(reply)
                        }
                    case .statusLine(let agentID, let status):
                        let source = self.handler.statusLines
                        Task {
                            self.respond(await source.response(agentID: agentID, status: status))
                        }
                    case .mcp(let request):
                        self.answeringTool.withLock { $0 = true }
                        queue.asyncAfter(deadline: .now() + Self.toolTimeout) { [weak self] in
                            self?.connection.cancel()
                        }
                        let responder = self.handler.mcp
                        Task {
                            self.respond(await responder.response(to: request))
                        }
                    }
                    return
                case .failed(let status):
                    self.respond(status.response)
                    return
                }
            }
            if isComplete || error != nil {
                self.connection.cancel()
            } else {
                self.receive(on: queue)
            }
        }
    }

    private func respond(_ response: Data) {
        connection.send(
            content: response,
            isComplete: true,
            completion: .contentProcessed { _ in
                self.connection.cancel()
            }
        )
    }
}
