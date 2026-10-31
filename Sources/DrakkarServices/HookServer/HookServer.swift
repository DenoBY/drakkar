import DrakkarCore
import Foundation
import Network
import Synchronization
import os

/// Text added to the agent's context when a session or a subagent starts in the pane `agentID`; `nil`
/// adds nothing. `event` is the start of a session or a subagent (``AgentEvent/contextMoment``).
package typealias SessionContextProvider = @Sendable (_ agentID: String, _ event: AgentEvent) async -> String?

/// Waits for reports of the workspaces the agent in the pane `agentID` created and returns the answer that
/// wakes it with them; `nil` when there are none to wait for, or the wait ended without one.
///
/// Cancelled when the hook's connection goes away.
package typealias WorkspaceReportsProvider = @Sendable (_ agentID: String) async -> WorkspaceReportAnswer?

/// Reports for a hook waiting since the agent's turn ended; they count as given only once the reply went out.
package struct WorkspaceReportAnswer: Sendable {
    /// The text that wakes the agent.
    package var text: String
    /// Called once: true when the reply was written to the hook's connection, false when it never was, such
    /// as when the hook went away first.
    package var settle: @Sendable (_ sent: Bool) -> Void

    package init(text: String, settle: @escaping @Sendable (_ sent: Bool) -> Void) {
        self.text = text
        self.settle = settle
    }
}

/// Takes what the agent passed to the status line of the pane `agentID` (`nil` when the request
/// named none) and returns Drakkar's line for it, ANSI colours included.
package typealias StatusLineProvider = @Sendable (_ agentID: String?, _ status: AgentUsage) async -> String

/// Returns the folders the agent in the pane `agentID` may edit files in; `nil` lets it edit anywhere,
/// as the main checkout's agent does.
package typealias EditScopeProvider = @Sendable (_ agentID: String) async -> AgentEditScope?

/// A hook of a flow line, posted to `/flow` by a flow plugin's `hooks.json`.
package struct FlowCheckRequest: Sendable, Hashable {
    /// The agent whose hook posted it, whose ``FlowDialect`` reads it.
    package var agent: AgentKind
    /// The pane from `X-Drakkar-Agent`, `nil` when the request named none.
    package var agentID: String?
    /// The line's id, from the `line` query item.
    package var line: String
    /// The fingerprint of the line as its hook was written, from the `check` query item; `nil` from
    /// the hooks of a session started before hooks carried one.
    package var check: String?
    /// The hook's JSON input as the agent sent it.
    package var body: Data

    package init(agent: AgentKind, agentID: String?, line: String, check: String?, body: Data) {
        self.agent = agent
        self.agentID = agentID
        self.line = line
        self.check = check
        self.body = body
    }
}

/// Runs the check of a flow line and returns the hook's JSON output, `nil` for an empty reply.
package typealias FlowCheckProvider = @Sendable (FlowCheckRequest) async -> Data?

/// An agent's copy the agent's hook just made or reused, posted to `/copy` for the
/// project's synced and copied files.
package struct AgentCopyRequest: Sendable, Hashable {
    /// The pane from `X-Drakkar-Agent`, `nil` when the request named none.
    package var agentID: String?
    /// The copy, an absolute path from the body; nothing has checked yet that it is one.
    package var copy: URL
    /// True when the hook reused a copy it made before: it gets the links, not the copied files again.
    package var reused: Bool

    package init(agentID: String?, copy: URL, reused: Bool = false) {
        self.agentID = agentID
        self.copy = copy
        self.reused = reused
    }
}

/// Links the project's synced files into an agent's copy and copies its copy list; the hook waits until
/// it returns.
///
/// Returns false when it did nothing for the copy, such as for a pane Drakkar does not know or links that
/// failed: the hook then links the agent's own files itself.
package typealias AgentCopyFilesProvider = @Sendable (AgentCopyRequest) async -> Bool

/// Receives the hook events of the agents Drakkar started.
package protocol HookServer: Sendable {
    /// The agents' events, translated from their hooks, in arrival order; one consumer.
    var events: AsyncStream<AgentEvent> { get }

    /// Yields each time the listener failed and its port could not be had back: agents no longer
    /// reach Drakkar until ``listenAgain()`` binds a new port and the hook settings are written
    /// again. One consumer.
    var outages: AsyncStream<Void> { get }

    /// Yields the agent of each MCP request that came with `${DRAKKAR_TOKEN}` itself as its token: that
    /// agent no longer fills in the variables of its MCP config's headers, so it cannot use Drakkar's
    /// tools. The agent comes from `HookHeader.agentKind`, the default one without it. The
    /// request is still refused. One consumer.
    var unexpandedMCPHeaders: AsyncStream<AgentKind> { get }

    /// Starts listening on a new port with a new token, after an outage (Restart listening).
    ///
    /// The old port may be held by another process by now, and the agents started before keep
    /// sending it the old token: from here on that token is refused.
    ///
    /// - Returns: The URL and token to write into the hook settings again.
    /// - Throws: `HookServerError.listenFailed`.
    func listenAgain() async throws(HookServerError) -> HookEndpoint

    /// Starts listening, or returns the endpoint when already listening.
    ///
    /// When the listener fails later, the server binds the same port again; only when that cannot
    /// be done does the next call bind a new port: write the hook settings again with the endpoint
    /// it returns.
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

    /// Sets where the edit scope of a workspace's agent comes from.
    ///
    /// A `PreToolUse` of a file-editing tool then waits for it, and its reply refuses a file outside
    /// the scope (``AgentHookDialect/editRefusal(for:scope:)``); until then, and for an agent without a
    /// scope, the reply is empty.
    func provideEditScopes(_ provider: @escaping EditScopeProvider) async

    /// Sets who answers the MCP tools at `HookEndpoint.mcpURL`; until then calls say to wait.
    func provideMCPTools(_ handler: any MCPToolHandler) async

    /// Sets who takes the status line input `StatusLineScript` posts and renders the line; until then
    /// the reply is empty.
    func provideStatusLine(_ provider: @escaping StatusLineProvider) async

    /// Sets who runs the checks of flow lines posted to `/flow`; until then the reply is empty.
    func provideFlowChecks(_ provider: @escaping FlowCheckProvider) async

    /// Sets who gives the agents' copies posted to `/copy` their synced and copied files; until then the
    /// reply is 503 and the hook links the agent's own files itself.
    func provideAgentCopyFiles(_ provider: @escaping AgentCopyFilesProvider) async

    /// Sets who answers the waits for workspace reports posted to `/reports`; until then the reply is
    /// empty, and the agent is not woken.
    func provideWorkspaceReports(_ provider: @escaping WorkspaceReportsProvider) async

    /// Forgets what it keeps of the session `session`, whose process is gone without telling, such as one of a
    /// pane that closed or exited.
    func forget(session: String)
}

extension HookServer {
    /// A server that never loses its listener, such as a fake in a harness.
    package var outages: AsyncStream<Void> { AsyncStream { _ in } }

    /// A server no agent's MCP client reaches, such as a fake in a harness, never sees unfilled headers.
    package var unexpandedMCPHeaders: AsyncStream<AgentKind> { AsyncStream { _ in } }

    /// A server that never loses its listener listens where it did.
    package func listenAgain() async throws(HookServerError) -> HookEndpoint {
        try await start()
    }

    /// A server no hook script reaches, such as a fake in a harness, has no copies to fill.
    package func provideAgentCopyFiles(_ provider: @escaping AgentCopyFilesProvider) async {}

    /// A server no agent's hooks reach, such as a fake in a harness, has no edits to refuse.
    package func provideEditScopes(_ provider: @escaping EditScopeProvider) async {}

    /// A server no hook script reaches, such as a fake in a harness, wakes no agent.
    package func provideWorkspaceReports(_ provider: @escaping WorkspaceReportsProvider) async {}

    /// A server that keeps nothing of the sessions, such as a fake in a harness, has nothing to forget.
    package func forget(session: String) {}
}

/// Why the hook server is not running.
package enum HookServerError: Error, Sendable, Hashable {
    case listenFailed(reason: String)
}

/// `HookServer` on HTTP over TCP on 127.0.0.1, at a port the system picks.
///
/// A request is accepted only with the token in `X-Drakkar-Token`, so other local processes cannot
/// fake agent status or call tools. `POST /hook` takes hook events, read in the dialect of the agent
/// `X-Drakkar-Agent-Kind` names (``AgentHookDialect``): every one gets an empty reply, Drakkar watches and
/// never decides, except the start of a session or a subagent, whose reply may carry context for the agent,
/// such as the projects of a workspace of a folder of several, and a file edit, whose reply refuses a file
/// outside the workspace of the agent. `POST /mcp`
/// is Drakkar's MCP server (Streamable HTTP, plain JSON replies, no session); `GET /mcp` gets 405, as there is no
/// stream of server messages. `POST /statusline` takes the status line input of an agent and answers
/// with Drakkar's line as plain text.
///
/// `POST /flow?line=<id>&check=<fingerprint>&limit=<s>` runs a flow line's check (`FlowCheckProvider`) and
/// answers with its decision. It is not a hook event: nothing reaches `events`. A check may run a test
/// suite, so such a request waits up to its line's limit plus 5 s instead of the 10 s of the others,
/// and once its head is read it moves to a pool of its own: busy checks never take the slots status
/// hooks need.
///
/// `POST /copy` with `{"copy": "<absolute path>", "reused": false}` comes from the hook that made an agent's
/// copy: the reply, empty, waits until the agent copy has the project's synced and copied
/// files (`AgentCopyFilesProvider`); 404 says Drakkar did nothing for it. At `HookServerTiming.copyDeadline`,
/// before the hook's curl gives up, the copy stops and the reply is 202: the links come first, so the hook
/// links nothing itself. Copying a large folder takes a while, so it shares the flow checks' pool, and it
/// is not a hook event either.
///
/// `POST /reports` comes from the hook that waits, once the agent's turn ends, for reports of the workspaces
/// the agent created: the reply, plain text, holds them once they are in, and is empty when there are none
/// to wait for or the wait ends. It may wait for hours, so it takes a slot of a pool of its own, apart from
/// the flow checks' and the status hooks'; a hook that goes away ends its wait.
package actor LocalHookServer: HookServer {
    private static let log = Logger(subsystem: "dev.drakkar", category: "hooks")

    package nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let feed: AgentEventFeed
    package nonisolated let outages: AsyncStream<Void>
    private let outageSink: AsyncStream<Void>.Continuation
    package nonisolated let unexpandedMCPHeaders: AsyncStream<AgentKind>
    private let unexpandedSink: AsyncStream<AgentKind>.Continuation
    /// Replaced by ``listenAgain()``; a listener checks the token it was bound with.
    private var token: String
    private let slots: ConnectionSlots
    private let longSlots: ConnectionSlots
    private let reportSlots: ConnectionSlots
    private let contexts = SessionContextSource()
    private let editScopes = EditScopeSource()
    private let mcpTools = MCPToolSource()
    private let statusLines = StatusLineSource()
    private let flowChecks = FlowCheckSource()
    private let agentCopies = AgentCopySource()
    private let workspaceReports = WorkspaceReportSource()
    private let timing: HookServerTiming
    private let version: String
    private let agents: AgentRegistry
    private let dialects: AgentHookDialects
    private let queue = DispatchQueue(label: "dev.drakkar.hooks")
    private var listener: NWListener?
    private var endpoint: HookEndpoint?
    private var stopped = false

    /// Creates a stopped server.
    ///
    /// - Parameters:
    ///   - token: Secret the requests must carry; a fresh random one by default.
    ///   - maxConnections: Connections served at once; more are closed as they arrive.
    ///   - maxLongRequests: Flow checks and copies answered at once, apart from `maxConnections`; more
    ///     get 503.
    ///   - maxReportWaits: Waits for workspace reports held at once, apart from both; more get 503.
    ///   - version: Drakkar's version, which the MCP server reports.
    ///   - timing: How long requests and answers may take.
    ///   - agents: The agents whose files the MCP tools list before the store is ready.
    ///   - dialects: How each agent's hooks read and are answered.
    package init(
        token: String = LocalHookServer.makeToken(),
        maxConnections: Int = 32,
        maxLongRequests: Int = 16,
        maxReportWaits: Int = 64,
        version: String = "0.0.0",
        timing: HookServerTiming = HookServerTiming(),
        agents: AgentRegistry = AgentAdapters.registry,
        dialects: AgentHookDialects = AgentAdapters.hookDialects
    ) {
        self.token = token
        self.version = version
        self.agents = agents
        self.dialects = dialects
        self.timing = timing
        slots = ConnectionSlots(limit: maxConnections)
        longSlots = ConnectionSlots(limit: maxLongRequests)
        reportSlots = ConnectionSlots(limit: maxReportWaits)
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self, bufferingPolicy: .bufferingNewest(1024))
        feed = AgentEventFeed(translations: dialects.translations(), continuation: continuation)
        (outages, outageSink) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (unexpandedMCPHeaders, unexpandedSink) = AsyncStream.makeStream(
            of: AgentKind.self,
            bufferingPolicy: .bufferingNewest(1)
        )
    }

    deinit {
        listener?.cancel()
        continuation.finish()
        outageSink.finish()
        unexpandedSink.finish()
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
        let token = self.token
        let (listener, port) = try await listen(on: .any, token: token)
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
        watch(listener)
        let endpoint = HookEndpoint(url: url, token: token)
        self.listener = listener
        self.endpoint = endpoint
        Self.log.info("Hook server listening on port \(port, privacy: .public)")
        return endpoint
    }

    package func listenAgain() async throws(HookServerError) -> HookEndpoint {
        guard !stopped else { throw .listenFailed(reason: "stopped") }
        listener?.cancel()
        listener = nil
        endpoint = nil
        token = Self.makeToken()
        return try await start()
    }

    /// Binds a listener to `port` on 127.0.0.1 that serves requests carrying `token`, and returns it
    /// with its port once ready.
    private func listen(on port: NWEndpoint.Port, token: String) async throws(HookServerError) -> (NWListener, UInt16) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw .listenFailed(reason: error.localizedDescription)
        }
        let handler = RequestHandler(
            token: token,
            feed: feed,
            unexpandedMCPHeaders: unexpandedSink,
            contexts: contexts,
            editScopes: editScopes,
            statusLines: statusLines,
            flowChecks: flowChecks,
            agentCopies: agentCopies,
            workspaceReports: workspaceReports,
            mcp: MCPResponder(tools: mcpTools, serverVersion: version, agents: agents),
            dialects: dialects,
            timing: timing
        )
        let queue = self.queue
        let slots = self.slots
        let pools = LongPools(requests: longSlots, reportWaits: reportSlots)
        listener.newConnectionHandler = { connection in
            guard slots.acquire() else {
                connection.cancel()
                return
            }
            HookConnection(connection: connection, handler: handler, slot: HeldSlot(slots), pools: pools)
                .start(on: queue)
        }
        return (listener, try await Self.waitUntilReady(listener, on: queue))
    }

    /// Reports a failure of `listener` once it is serving.
    private func watch(_ listener: NWListener) {
        let id = ObjectIdentifier(listener)
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                Task { await self?.listenerFailed(id, reason: error.localizedDescription) }
            }
        }
    }

    package func provideSessionContext(_ provider: @escaping SessionContextProvider) {
        contexts.set(provider)
    }

    package func provideEditScopes(_ provider: @escaping EditScopeProvider) async {
        editScopes.set(provider)
    }

    package func provideMCPTools(_ handler: any MCPToolHandler) {
        mcpTools.set(handler)
    }

    package func provideStatusLine(_ provider: @escaping StatusLineProvider) {
        statusLines.set(provider)
    }

    package func provideFlowChecks(_ provider: @escaping FlowCheckProvider) {
        flowChecks.set(provider)
    }

    // Async as the requirement is: a synchronous one loses to the protocol extension's empty default
    // when called from outside the actor.
    package func provideAgentCopyFiles(_ provider: @escaping AgentCopyFilesProvider) async {
        agentCopies.set(provider)
    }

    // Async for the same reason.
    package func provideWorkspaceReports(_ provider: @escaping WorkspaceReportsProvider) async {
        workspaceReports.set(provider)
    }

    package nonisolated func forget(session: String) {
        feed.forget(session: session)
    }

    /// Flow checks and copies being answered now.
    nonisolated var openLongRequests: Int {
        longSlots.count
    }

    /// Waits for workspace reports held now.
    nonisolated var openReportWaits: Int {
        reportSlots.count
    }

    package func stop() {
        stopped = true
        listener?.cancel()
        listener = nil
        endpoint = nil
        continuation.finish()
        outageSink.finish()
        unexpandedSink.finish()
    }

    /// Binds the port of a listener that failed after it was ready again, so the agents running with
    /// its URL keep reporting; when the port cannot be had back, forgets the endpoint, so the next
    /// `start()` binds a new port, and says so through `outages`.
    func listenerFailed(_ id: ObjectIdentifier, reason: String) async {
        guard let listener, ObjectIdentifier(listener) == id, let endpoint else { return }
        Self.log.fault("Hook server stopped listening: \(reason, privacy: .public)")
        listener.cancel()
        self.listener = nil
        if let number = endpoint.url.port.flatMap(UInt16.init(exactly:)), let port = NWEndpoint.Port(rawValue: number) {
            for delay in timing.relistenDelays {
                try? await Task.sleep(for: delay)
                // Re-check after await: stop() may have run, or this endpoint be gone.
                guard !stopped, self.listener == nil, self.endpoint == endpoint else { return }
                guard let again = try? await listen(on: port, token: endpoint.token).0 else { continue }
                guard !stopped, self.listener == nil, self.endpoint == endpoint else {
                    again.cancel()
                    return
                }
                watch(again)
                self.listener = again
                Self.log.info("Hook server listening again on port \(number, privacy: .public)")
                return
            }
        }
        Self.log.fault("Hook server could not listen on its port again")
        guard self.endpoint == endpoint else { return }
        self.endpoint = nil
        outageSink.yield()
    }

    /// The listener serving now, to fail it in tests.
    var listenerID: ObjectIdentifier? {
        listener.map(ObjectIdentifier.init)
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
    case flow = "/flow"
    case copy = "/copy"
    case reports = "/reports"

    /// The route of a request target, the query left out; `nil` for any other path.
    init?(target: String) {
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        self.init(rawValue: String(path))
    }
}

extension HTTPHead {
    /// The agent ``HookHeader/agentKind`` names; the default agent when the header is missing or names no
    /// agent.
    var agentKind: AgentKind {
        let named = header(HookHeader.agentKind).flatMap(AgentKind.init(rawValue:))
        return named.flatMap { $0.isAgent ? $0 : nil } ?? .defaultAgent
    }
}

/// The pools a request leaves the general one for once its head is read: flow checks and copies take
/// minutes, waits for workspace reports hours.
struct LongPools: Sendable {
    let requests: ConnectionSlots
    let reportWaits: ConnectionSlots

    /// The pool of a request to `route`; `nil` for one that stays in the general pool.
    func pool(of route: Route?) -> ConnectionSlots? {
        switch route {
        case .flow, .copy: requests
        case .reports: reportWaits
        default: nil
        }
    }
}

/// Checks a request and turns it into a hook event or an MCP message.
struct RequestHandler: Sendable {
    private static let log = Logger(subsystem: "dev.drakkar", category: "hooks")

    let token: String
    let feed: AgentEventFeed
    let unexpandedMCPHeaders: AsyncStream<AgentKind>.Continuation
    let contexts: SessionContextSource
    let editScopes: EditScopeSource
    let statusLines: StatusLineSource
    let flowChecks: FlowCheckSource
    let agentCopies: AgentCopySource
    let workspaceReports: WorkspaceReportSource
    let mcp: MCPResponder
    let dialects: AgentHookDialects
    let timing: HookServerTiming

    /// What to answer a request with.
    enum Reply: Sendable, Hashable {
        case status(HTTPStatus)
        /// A flow line's check; the reply is its decision, given within `deadline`.
        case flow(FlowCheckRequest, deadline: Duration)
        /// An agent's copy to give the copy list; the empty reply comes once it is copied, within `deadline`.
        case copy(AgentCopyRequest, deadline: Duration)
        /// A wait for reports of the workspaces the agent in the pane `agentID` created; the reply holds
        /// them, or is empty by `deadline`.
        case reports(agentID: String, deadline: Duration)
        /// A session or subagent of `agent` started in the pane `agentID` (`event` has a
        /// ``AgentEvent/contextMoment``); the reply may carry context for it.
        case sessionStart(agent: AgentKind, agentID: String, event: AgentEvent)
        /// A file-editing tool of `agent` is about to run in the pane `agentID`; the reply may refuse it.
        case editGuard(agent: AgentKind, agentID: String, body: Data)
        /// An MCP message; ``MCPResponder`` answers it, which may take as long as creating worktrees.
        case mcp(HTTPRequest)
        /// The status line input of the pane `agentID`; the reply is Drakkar's line.
        case statusLine(agentID: String?, status: AgentUsage)
    }

    /// Refuses a request by its head, before its body is read.
    ///
    /// - Returns: The status to answer with, `nil` when the body may be read.
    func check(_ head: HTTPHead) -> HTTPStatus? {
        guard let route = Route(target: head.path) else { return .notFound }
        let sent = head.header(HookHeader.token)
        guard let sent, Self.constantTimeEqual(sent, token) else {
            refused(token: sent, route: route, head: head)
            return .unauthorized
        }
        guard head.method == "POST" else { return .methodNotAllowed }
        return nil
    }

    /// The token header as Drakkar writes it, for the agent to fill in from the pane's environment.
    static let unexpandedToken = "${\(DrakkarEnvironment.token)}"

    /// Logs a request refused for its token; one that carries ``unexpandedToken`` on `/mcp` is also
    /// said through `unexpandedMCPHeaders` with the agent that sent it, as that agent lost Drakkar's tools.
    private func refused(token sent: String?, route: Route, head: HTTPHead) {
        guard sent == Self.unexpandedToken else {
            Self.log.error("Hook request without a valid token refused")
            return
        }
        let product = head.agentKind.productName
        guard route == .mcp else {
            // The hooks lost their headers too; that costs statuses, not tools, and has no notice.
            Self.log.error(
                "Hook request with an unexpanded token: \(product, privacy: .public) did not fill in the headers"
            )
            return
        }
        Self.log.error("MCP request with an unexpanded token: \(product, privacy: .public) did not fill in the headers")
        unexpandedMCPHeaders.yield(head.agentKind)
    }

    /// Publishes the event in a request that passed `check(_:)` and returns what to answer with.
    func handle(_ request: HTTPRequest) -> Reply {
        let route = Route(target: request.head.path)
        if route == .mcp {
            return .mcp(request)
        }
        let agent = request.header(HookHeader.agent).flatMap { $0.isEmpty ? nil : $0 }
        let kind = request.head.agentKind
        let dialect = dialects[kind]
        if route == .flow {
            // Not a hook event of the agent: the line's own hook, so `events` never sees it.
            return flowCheck(request, of: kind, agentID: agent)
        }
        if route == .copy {
            guard let body = Self.agentCopy(in: request.body) else { return .status(.badRequest) }
            return .copy(
                AgentCopyRequest(agentID: agent, copy: body.copy, reused: body.reused),
                deadline: timing.copyDeadline
            )
        }
        if route == .reports {
            // Not a hook event either: the agent's Stop came to `/hook` on its own.
            guard let agent else { return .status(.ok) }
            return .reports(agentID: agent, deadline: timing.reportWait)
        }
        if route == .statusLine {
            guard let status = try? dialect.usage(statusLine: request.body) else { return .status(.badRequest) }
            return .statusLine(agentID: agent, status: status)
        }
        do {
            let reading = try feed.publish(request.body, of: kind, agentID: agent, receivedAt: Date())
            return reply(to: reading, of: kind, agentID: agent, body: request.body)
        } catch {
            Self.log.error("Unreadable hook event: \(String(describing: error), privacy: .public)")
            return .status(.badRequest)
        }
    }

    /// The reply to a published hook event: context for a starting session, a check of a file edit,
    /// an empty reply for the rest.
    private func reply(to reading: AgentHookReading, of kind: AgentKind, agentID: String?, body: Data) -> Reply {
        guard let agentID else { return .status(.ok) }
        switch reading.reply {
        case .context where contexts.isSet:
            guard let event = reading.event else { return .status(.ok) }
            return .sessionStart(agent: kind, agentID: agentID, event: event)
        case .editCheck where editScopes.isSet:
            return .editGuard(agent: kind, agentID: agentID, body: body)
        default:
            return .status(.ok)
        }
    }

    /// A `/flow` request with its line, fingerprint and deadline from the query; 400 without a line.
    ///
    /// The `flow` older hooks send is ignored: the pane's project decides the flow.
    ///
    /// The deadline is the `limit` the line's hook names (its whole budget, `FlowLine.checkBudget`),
    /// at most the longest budget a line can have, plus `HookServerTiming.flowCheckMargin`; without
    /// one, the default limit.
    func flowCheck(_ request: HTTPRequest, of agent: AgentKind, agentID: String?) -> Reply {
        let items = URLComponents(string: "http://localhost" + request.head.path)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let line = value("line") else { return .status(.badRequest) }
        let maxSeconds = (FlowLine.maxTimeLimit + FlowLine.snapshotLimit).components.seconds
        let limit = value("limit").flatMap(Int64.init).map { Duration.seconds(min(max($0, 1), maxSeconds)) }
        return .flow(
            FlowCheckRequest(agent: agent, agentID: agentID, line: line, check: value("check"), body: request.body),
            deadline: (limit ?? FlowLine.defaultTimeLimit) + timing.flowCheckMargin
        )
    }

    /// The copy a `/copy` body names, and whether it was reused: `{"copy": "<absolute path>", "reused":
    /// true}`, `reused` false when left out; `nil` for anything else.
    static func agentCopy(in body: Data) -> (copy: URL, reused: Bool)? {
        guard let decoded = try? JSONDecoder().decode(AgentCopyBody.self, from: body),
            decoded.copy.hasPrefix("/"), !decoded.copy.contains("\0")
        else { return nil }
        return (URL(filePath: decoded.copy, directoryHint: .isDirectory), decoded.reused ?? false)
    }

    private struct AgentCopyBody: Decodable {
        let copy: String
        let reused: Bool?
    }

    /// The reply to the start of a session or a subagent of `agent` in the pane `agentID`: the context as the
    /// hook's output in the agent's dialect, or an empty reply when there is none.
    func sessionStartResponse(agent: AgentKind, agentID: String, event: AgentEvent) async -> Data {
        guard let moment = event.contextMoment,
            let context = await contexts.context(for: agentID, event: event), !context.isEmpty
        else {
            return HTTPStatus.ok.response
        }
        return HTTPStatus.ok.response(json: dialects[agent].contextOutput(context, at: moment))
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
    func response(agentID: String?, status: AgentUsage) async -> Data {
        guard let provider = provider.withLock({ $0 }) else { return HTTPStatus.ok.response }
        return HTTPStatus.ok.response(text: await provider(agentID, status))
    }
}

/// The flow check provider, set once the app store is ready and read by every connection.
final class FlowCheckSource: Sendable {
    private let provider = Mutex<FlowCheckProvider?>(nil)

    func set(_ provider: @escaping FlowCheckProvider) {
        self.provider.withLock { $0 = provider }
    }

    /// The check's decision as the hook's JSON output; empty until a provider is set.
    func response(to request: FlowCheckRequest) async -> Data {
        guard let provider = provider.withLock({ $0 }), let output = await provider(request) else {
            return HTTPStatus.ok.response
        }
        return HTTPStatus.ok.response(json: output)
    }
}

/// The agent copy provider, set once the app store is ready and read by every connection.
final class AgentCopySource: Sendable {
    private let provider = Mutex<AgentCopyFilesProvider?>(nil)

    func set(_ provider: @escaping AgentCopyFilesProvider) {
        self.provider.withLock { $0 = provider }
    }

    /// Gives `request.copy` the synced and copied files and returns the reply: 404 when the provider did
    /// nothing for it, 503 until a provider is set; either way the hook links the agent's files itself.
    func copy(_ request: AgentCopyRequest) async -> Data {
        guard let provider = provider.withLock({ $0 }) else { return HTTPStatus.serviceUnavailable.response }
        return await provider(request) ? HTTPStatus.ok.response : HTTPStatus.notFound.response
    }
}

/// The provider of workspace reports, set once the app store is ready and read by every connection.
final class WorkspaceReportSource: Sendable {
    private let provider = Mutex<WorkspaceReportsProvider?>(nil)

    func set(_ provider: @escaping WorkspaceReportsProvider) {
        self.provider.withLock { $0 = provider }
    }

    /// The reports for the agent in the pane `agentID` as a plain-text reply once they are in, with what to
    /// call once it is written or not; empty when there are none to wait for, and until a provider is set.
    func response(agentID: String) async -> LongAnswer {
        guard let provider = provider.withLock({ $0 }), let answer = await provider(agentID) else {
            return LongAnswer(HTTPStatus.ok.response)
        }
        return LongAnswer(HTTPStatus.ok.response(text: answer.text), settle: answer.settle)
    }
}

/// The reply of a long request, and what to call once it is written or never is.
struct LongAnswer: Sendable {
    let response: Data
    let settle: (@Sendable (_ sent: Bool) -> Void)?

    init(_ response: Data, settle: (@Sendable (_ sent: Bool) -> Void)? = nil) {
        self.response = response
        self.settle = settle
    }
}

/// Translates the hook events of every connection in the order they are read and publishes them.
final class AgentEventFeed: Sendable {
    private let translations: [AgentKind: any AgentHookTranslation]
    private let continuation: AsyncStream<AgentEvent>.Continuation

    /// Makes a feed of `translations` into `continuation`; the default agent's translation takes the hooks
    /// of a kind without one.
    init(translations: [AgentKind: any AgentHookTranslation], continuation: AsyncStream<AgentEvent>.Continuation) {
        self.translations = translations
        self.continuation = continuation
    }

    /// Forgets what the translations keep of `session`.
    func forget(session: String) {
        for translation in translations.values {
            translation.forget(session: session)
        }
    }

    /// Reads the hook `body` of `agent`, publishes the agent event it tells, if any, and returns it with what
    /// the reply holds.
    ///
    /// - Throws: When the body is not a hook of the agent.
    func publish(_ body: Data, of agent: AgentKind, agentID: String?, receivedAt: Date) throws -> AgentHookReading {
        guard let translation = translations[agent] ?? translations[.defaultAgent] else {
            return AgentHookReading(event: nil, reply: .empty)
        }
        // Yields under the translation's lock: the stream keeps the order of the translation.
        return try translation.translate(body, agentID: agentID, receivedAt: receivedAt) { event in
            continuation.yield(event)
        }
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

    func context(for agentID: String, event: AgentEvent) async -> String? {
        guard let provider = provider.withLock({ $0 }) else { return nil }
        return await provider(agentID, event)
    }
}

/// The edit scope provider, set once the app store is ready and read by every connection.
final class EditScopeSource: Sendable {
    private let provider = Mutex<EditScopeProvider?>(nil)

    func set(_ provider: @escaping EditScopeProvider) {
        self.provider.withLock { $0 = provider }
    }

    var isSet: Bool {
        provider.withLock { $0 != nil }
    }

    /// The reply to the file edit `body` of the pane `agentID`: a refusal in `dialect`, or an empty reply.
    func response(agentID: String, body: Data, dialect: any AgentHookDialect) async -> Data {
        guard let provider = provider.withLock({ $0 }), let scope = await provider(agentID),
            let output = dialect.editRefusal(for: body, scope: scope)
        else { return HTTPStatus.ok.response }
        return HTTPStatus.ok.response(json: output)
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

/// The slot one connection holds: in the general pool until a `/flow` or `/copy` head moves it to the
/// long requests' pool.
final class HeldSlot: Sendable {
    private struct Held {
        var pool: ConnectionSlots
        var released = false
    }

    private let held: Mutex<Held>

    /// Holds a slot already acquired in `pool`.
    init(_ pool: ConnectionSlots) {
        held = Mutex(Held(pool: pool))
    }

    /// Takes a slot in `other` and gives back the one held; `false` when `other` is full, and the
    /// held slot stays.
    func move(to other: ConnectionSlots) -> Bool {
        held.withLock { held in
            guard !held.released, other.acquire() else { return false }
            held.pool.release()
            held.pool = other
            return true
        }
    }

    /// Gives the slot back; a slot given back already stays so.
    func release() {
        held.withLock { held in
            guard !held.released else { return }
            held.released = true
            held.pool.release()
        }
    }
}

/// How long the hook server waits for requests and their answers.
package struct HookServerTiming: Sendable, Hashable {
    /// How long after the connection opened a request must be read in full and answered.
    ///
    /// A hook's reply not sent by then is dropped too; MCP calls, flow checks and copies have deadlines
    /// of their own.
    package var requestTimeout: Duration
    /// How much longer than its line's time limit a flow check may take to answer: the runner stops
    /// the command at the limit and then needs a moment to reply.
    package var flowCheckMargin: Duration
    /// How long copying the copy list into an agent's copy may take.
    ///
    /// Then the copy stops, goes without the rest, and the hook that made the copy gets 202 before it
    /// gives up.
    package var copyDeadline: Duration
    /// How long a wait for workspace reports may take; then the reply is empty, before the hook's curl
    /// gives up.
    package var reportWait: Duration
    /// Pauses before each try to bind the port of a failed listener again.
    package var relistenDelays: [Duration]

    /// Seconds a wait for workspace reports takes at most by default; the agent's hook waits a little longer.
    package static let reportWaitSeconds = 86_400

    package init(
        requestTimeout: Duration = .seconds(10),
        flowCheckMargin: Duration = .seconds(5),
        copyDeadline: Duration = .seconds(300),
        reportWait: Duration = .seconds(reportWaitSeconds),
        relistenDelays: [Duration] = [.milliseconds(250), .seconds(1), .seconds(4), .seconds(15)]
    ) {
        self.requestTimeout = requestTimeout
        self.flowCheckMargin = flowCheckMargin
        self.copyDeadline = copyDeadline
        self.reportWait = reportWait
        self.relistenDelays = relistenDelays
    }
}

/// One accepted connection: reads a request, answers, closes.
private final class HookConnection: Sendable {
    /// How long a read MCP request may take to answer: `create_workspaces` adds worktrees.
    private static let toolTimeout = DispatchTimeInterval.seconds(120)
    private static let readSize = 64 * 1024

    private let connection: NWConnection
    private let handler: RequestHandler
    private let slot: HeldSlot
    private let reader: Mutex<HTTPRequestReader>
    /// Set once an MCP request, a flow check, a copy or a wait for workspace reports is read, so the request
    /// timeout leaves its answer to the deadline of its own.
    private let answeringLong = Mutex(false)
    /// Set once a long answer is on its way, by its work or its deadline: the other sends nothing.
    private let answerClaimed = Mutex(false)
    /// The work of a long answer, cancelled when the connection ends before it is done.
    private let work = Mutex<Task<Void, Never>?>(nil)

    init(connection: NWConnection, handler: RequestHandler, slot: HeldSlot, pools: LongPools) {
        self.connection = connection
        self.handler = handler
        self.slot = slot
        reader = Mutex(
            HTTPRequestReader(check: { head in
                if let refused = handler.check(head) { return refused }
                // Checked and authorised: a long request gives its general slot back for one of its pool.
                guard let pool = pools.pool(of: Route(target: head.path)) else { return nil }
                return slot.move(to: pool) ? nil : .serviceUnavailable
            })
        )
    }

    func start(on queue: DispatchQueue) {
        let slot = self.slot
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .waiting:
                self?.connection.cancel()
            case .cancelled:
                // Delivered once per connection, whatever ended it.
                slot.release()
                self?.work.withLock { $0 }?.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.dispatchInterval(handler.timing.requestTimeout)) { [weak self] in
            guard let self, !self.answeringLong.withLock({ $0 }) else { return }
            self.connection.cancel()
        }
        receive(on: queue)
    }

    private static func dispatchInterval(_ duration: Duration) -> DispatchTimeInterval {
        let (seconds, attoseconds) = duration.components
        return .milliseconds(Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000))
    }

    private func receive(on queue: DispatchQueue) {
        // The pending receive keeps this object alive until the request is read or the connection ends.
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                switch self.reader.withLock({ $0.append(data) }) {
                case .incomplete:
                    break
                case .complete(let request):
                    self.answer(self.handler.handle(request), on: queue)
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

    private func answer(_ reply: RequestHandler.Reply, on queue: DispatchQueue) {
        switch reply {
        case .status(let status):
            respond(status.response)
        case .sessionStart(let agent, let agentID, let event):
            let handler = self.handler
            Task {
                let reply = await handler.sessionStartResponse(agent: agent, agentID: agentID, event: event)
                self.respond(reply)
            }
        case .editGuard(let agent, let agentID, let body):
            let source = handler.editScopes
            let dialect = handler.dialects[agent]
            Task {
                self.respond(await source.response(agentID: agentID, body: body, dialect: dialect))
            }
        case .statusLine(let agentID, let status):
            let source = handler.statusLines
            Task {
                self.respond(await source.response(agentID: agentID, status: status))
            }
        case .mcp(let request):
            answeringLong.withLock { $0 = true }
            queue.asyncAfter(deadline: .now() + Self.toolTimeout) { [weak self] in
                self?.connection.cancel()
            }
            let responder = handler.mcp
            Task {
                self.respond(await responder.response(to: request))
            }
        case .flow(let request, let deadline):
            let source = handler.flowChecks
            answerLong(within: deadline, on: queue) { LongAnswer(await source.response(to: request)) }
        case .copy(let request, let deadline):
            let source = handler.agentCopies
            answerLong(within: deadline, on: queue, atDeadline: HTTPStatus.accepted.response) {
                LongAnswer(await source.copy(request))
            }
        case .reports(let agentID, let deadline):
            let source = handler.workspaceReports
            answerLong(within: deadline, on: queue, atDeadline: HTTPStatus.ok.response) {
                await source.response(agentID: agentID)
            }
            watchHangUp()
        }
    }

    /// Ends the connection, and with it the work of its answer, when the caller goes away: the hook of an
    /// agent that quit.
    private func watchHangUp() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { _, _, isComplete, error in
            if isComplete || error != nil {
                self.connection.cancel()
            } else {
                // Bytes after the request mean nothing; the end of the stream does.
                self.watchHangUp()
            }
        }
    }

    /// Answers with what `work` returns; past `deadline` cancels `work` and answers `atDeadline`, or drops
    /// the connection without one.
    ///
    /// The answer's `settle` learns whether it went out.
    private func answerLong(
        within deadline: Duration,
        on queue: DispatchQueue,
        atDeadline: Data? = nil,
        _ work: @escaping @Sendable () async -> LongAnswer
    ) {
        answeringLong.withLock { $0 = true }
        let task = Task {
            let answer = await work()
            if self.claimAnswer() {
                self.respond(answer.response, settle: answer.settle)
            } else {
                answer.settle?(false)
            }
        }
        self.work.withLock { $0 = task }
        // Past the deadline the caller is about to give up, or waits only for `atDeadline`: stop the check's
        // command or the copy too.
        queue.asyncAfter(deadline: .now() + Self.dispatchInterval(deadline)) { [weak self] in
            task.cancel()
            guard let self else { return }
            if let atDeadline, self.claimAnswer() {
                self.respond(atDeadline)
            } else {
                self.connection.cancel()
            }
        }
    }

    /// Claims the reply; true only for the first to ask, the work's answer or the deadline's.
    private func claimAnswer() -> Bool {
        answerClaimed.withLock { claimed in
            defer { claimed = true }
            return !claimed
        }
    }

    /// Sends `response` and closes; `settle` learns whether it was written, on a connection still open.
    private func respond(_ response: Data, settle: (@Sendable (_ sent: Bool) -> Void)? = nil) {
        // Answered, the connection serves no one: its slot is free before the caller can open the
        // next one, not once the cancel reaches the hooks' queue, which a loaded machine runs late.
        slot.release()
        connection.send(
            content: response,
            isComplete: true,
            completion: .contentProcessed { error in
                settle?(error == nil)
                self.connection.cancel()
            }
        )
    }
}
