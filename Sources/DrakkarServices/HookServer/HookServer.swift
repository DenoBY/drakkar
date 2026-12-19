import DrakkarModel
import Foundation
import Network
import Synchronization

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

/// Gives the plain secrets the agent of a pane starts with, to a process of that pane only.
package struct AgentEnvironmentProvider: Sendable {
    /// The process session of the terminal of the pane `agentID`; `nil` without a running terminal, which gives
    /// no secrets.
    package var paneSession: @Sendable (_ agentID: String) async -> Int32?
    /// The secrets of the agent in the pane `agentID`, by variable.
    package var secrets: @Sendable (_ agentID: String) async -> [String: String]

    package init(
        paneSession: @escaping @Sendable (_ agentID: String) async -> Int32?,
        secrets: @escaping @Sendable (_ agentID: String) async -> [String: String]
    ) {
        self.paneSession = paneSession
        self.secrets = secrets
    }
}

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

/// Receives the hooks of the agents Drakkar started and answers them; their events go to this Mac's host
/// (``HookReceiver``), whose `agents` topic tells them.
package protocol HookServer: Sendable {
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

    /// Stops listening for good; `outages` and `unexpandedMCPHeaders` end, and the server cannot be started again.
    func stop() async

    /// Sets who answers the MCP tools at `HookEndpoint.mcpURL`; until then calls say to wait.
    func provideMCPTools(_ handler: any MCPToolHandler) async

    /// Sets who gives the plain secrets of the agent a shell's `claude` starts in a pane, posted to `/env`; until then
    /// none.
    func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) async

    /// Forgets what the hooks told of the session `session`, whose process is gone without telling, such as one of
    /// a pane that closed or exited.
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

    /// A server that keeps nothing of the sessions, such as a fake in a harness, has nothing to forget.
    package func forget(session: String) {}

    /// A server no shell's `claude` reaches, such as a fake in a harness, gives no secrets.
    package func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) async {}
}

/// Why the hook server is not running.
package enum HookServerError: Error, Sendable, Hashable {
    case listenFailed(reason: String)
}

/// `HookServer` on HTTP over TCP on 127.0.0.1, at a port the system picks.
///
/// A request is accepted only with the token in `X-Drakkar-Token`, so other local processes cannot
/// fake agent status or call tools; ``HookGate`` decides by the head, and ``HookSlots`` bounds the connections by
/// ``HookLimits``, as on a server. `POST /hook` takes hook events, which the receiver reads
/// (``HookReceiver``) and answers: every one gets an empty reply, Drakkar watches and never decides, except the start
/// of a session, whose reply may carry context for the agent, such as the projects of a workspace of a folder of
/// several or the reports it missed, and a file edit, whose reply refuses a file outside the workspace of the agent;
/// the receiver writes both in the agent's dialect. `POST /mcp`
/// is Drakkar's MCP server (Streamable HTTP, plain JSON replies, no session); `GET /mcp` gets 405, as there is no
/// stream of server messages. `POST /statusline` takes the status line input of an agent, hands it to the
/// receiver for the window's status bar, and answers empty.
///
/// `POST /flow?line=<id>&check=<fingerprint>&limit=<s>` runs a flow line's check (`FlowCheckProvider`, this Mac's
/// host) and answers with its decision. It is not a hook event: nothing reaches the receiver. A check may run a test
/// suite, so such a request waits up to its line's limit plus 5 s instead of the 10 s of the others,
/// and once its head is read it moves to a pool of its own (``HookPool``), as MCP calls and waits for reports do:
/// busy checks never take the slots status hooks need.
///
/// `POST /copy` with `{"copy": "<absolute path>", "reused": false}` comes from the hook that made an agent's
/// copy: the reply, empty, waits until this Mac's host gave the agent copy the project's synced and copied
/// files (``HookReceiver/fillAgentCopy(_:)``); 404 says it did nothing for it. At `HookServerTiming.copyDeadline`,
/// before the hook's curl gives up, the copy stops and the reply is 202: the links come first, so the hook
/// links nothing itself. Copying a large folder takes a while, so it shares the flow checks' pool, and it
/// is not a hook event either.
///
/// `POST /reports` comes from the hook that waits, once the agent's turn ends, for reports of the workspaces
/// the agent created: the reply, plain text, holds them once they are in, and is empty when there are none
/// to wait for or the wait ends. It may wait for hours, so it takes a slot of a pool of its own, apart from
/// the flow checks' and the status hooks'; a hook that goes away ends its wait.
package actor LocalHookServer: HookServer {
    private static let log = DrakkarLog(.hooks)

    private let receiver: any HookReceiver
    package nonisolated let outages: AsyncStream<Void>
    private let outageSink: AsyncStream<Void>.Continuation
    package nonisolated let unexpandedMCPHeaders: AsyncStream<AgentKind>
    private let unexpandedSink: AsyncStream<AgentKind>.Continuation
    /// Replaced by ``listenAgain()``; a listener checks the token it was bound with.
    private var token: String
    private let limits: HookLimits
    private let slots: HookSlots
    private let mcpTools = MCPToolSource()
    private let flowChecks = FlowCheckSource()
    private let workspaceReports = WorkspaceReportSource()
    private let agentEnvironments: AgentEnvironmentSource
    private let timing: HookServerTiming
    private let version: String
    private let agents: AgentDefinitions
    private let queue = DispatchQueue(label: "dev.drakkar.hooks")
    private var listener: NWListener?
    private var endpoint: HookEndpoint?
    private var stopped = false

    /// Creates a stopped server.
    ///
    /// - Parameters:
    ///   - receiver: Reads the hooks and status lines, this Mac's host.
    ///   - token: Secret the requests must carry; a fresh random one by default.
    ///   - limits: The connections of each pool, the sizes of a request and the time it may take to arrive.
    ///   - version: Drakkar's version, which the MCP server reports.
    ///   - timing: How long requests and answers may take.
    ///   - agents: The agents whose status lines it reads.
    ///   - workspaceReports: Answers the waits for workspace reports, this Mac's host; `nil` answers each empty,
    ///     waking no agent.
    ///   - flowChecks: Runs the checks of flow lines, this Mac's host; `nil` answers each empty.
    ///   - peers: The processes on the other ends of this Mac's connections, which prove the caller of `/env`;
    ///     none known refuses every caller.
    package init(
        receiver: any HookReceiver,
        token: String = HookGate.makeToken(),
        limits: HookLimits = .standard,
        version: String = "0.0.0",
        timing: HookServerTiming = HookServerTiming(),
        agents: AgentDefinitions = .known,
        workspaceReports: WorkspaceReportsProvider? = nil,
        flowChecks: FlowCheckProvider? = nil,
        peers: any LoopbackPeers = UnknownLoopbackPeers()
    ) {
        agentEnvironments = AgentEnvironmentSource(callers: HookCallerCheck(peers: peers))
        if let workspaceReports { self.workspaceReports.set(workspaceReports) }
        if let flowChecks { self.flowChecks.set(flowChecks) }
        self.receiver = receiver
        self.token = token
        self.version = version
        self.agents = agents
        self.timing = timing
        self.limits = limits
        slots = HookSlots(limits: limits)
        (outages, outageSink) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (unexpandedMCPHeaders, unexpandedSink) = AsyncStream.makeStream(
            of: AgentKind.self,
            bufferingPolicy: .bufferingNewest(1)
        )
    }

    deinit {
        listener?.cancel()
        outageSink.finish()
        unexpandedSink.finish()
    }

    /// Connections being served now in the general pool.
    nonisolated var openConnections: Int {
        slots.count(in: .general)
    }

    package func start() async throws(HookServerError) -> HookEndpoint {
        // `outages` has ended: a restarted server that lost its listener could tell no one.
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
        guard let url = URL(string: "http://127.0.0.1:\(port)\(HookRoute.hook.rawValue)") else {
            listener.cancel()
            throw .listenFailed(reason: "no URL for port \(port)")
        }
        watch(listener)
        let endpoint = HookEndpoint(url: url, token: token)
        self.listener = listener
        self.endpoint = endpoint
        Self.log.notice("Hook server listening on port \(port)")
        return endpoint
    }

    package func listenAgain() async throws(HookServerError) -> HookEndpoint {
        guard !stopped else { throw .listenFailed(reason: "stopped") }
        listener?.cancel()
        listener = nil
        endpoint = nil
        token = HookGate.makeToken()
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
            throw .listenFailed(reason: String(describing: error))
        }
        let handler = RequestHandler(
            gate: HookGate(token: token, routes: HookRoute.withShim),
            receiver: receiver,
            unexpandedMCPHeaders: unexpandedSink,
            flowChecks: flowChecks,
            workspaceReports: workspaceReports,
            agentEnvironments: agentEnvironments,
            mcp: MCPResponder(tools: mcpTools, serverVersion: version),
            agents: agents,
            timing: timing
        )
        let queue = self.queue
        let slots = self.slots
        let limits = self.limits
        listener.newConnectionHandler = { connection in
            guard let slot = slots.admit() else {
                connection.cancel()
                return
            }
            HookConnection(connection: connection, handler: handler, slot: slot, limits: limits).start(on: queue)
        }
        return (listener, try await Self.waitUntilReady(listener, on: queue))
    }

    /// Reports a failure of `listener` once it is serving.
    private func watch(_ listener: NWListener) {
        let id = ObjectIdentifier(listener)
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                Task { await self?.listenerFailed(id, error: error) }
            }
        }
    }

    package func provideMCPTools(_ handler: any MCPToolHandler) {
        mcpTools.set(handler)
    }

    package func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) async {
        agentEnvironments.set(provider)
    }

    package nonisolated func forget(session: String) {
        receiver.queueForget(session: session)
    }

    /// Flow checks and copies being answered now.
    nonisolated var openLongRequests: Int {
        slots.count(in: .long)
    }

    /// MCP calls being answered now.
    nonisolated var openToolCalls: Int {
        slots.count(in: .tools)
    }

    /// Waits for workspace reports held now.
    nonisolated var openReportWaits: Int {
        slots.count(in: .reportWaits)
    }

    package func stop() {
        stopped = true
        listener?.cancel()
        listener = nil
        endpoint = nil
        outageSink.finish()
        unexpandedSink.finish()
    }

    /// Binds the port of a listener that failed after it was ready again, so the agents running with
    /// its URL keep reporting; when the port cannot be had back, forgets the endpoint, so the next
    /// `start()` binds a new port, and says so through `outages`.
    func listenerFailed(_ id: ObjectIdentifier, error: any Error) async {
        guard let listener, ObjectIdentifier(listener) == id, let endpoint else { return }
        Self.log.fault("Hook server stopped listening", error: error)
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
                Self.log.notice("Hook server listening again on port \(number)")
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
                    finish(.failure(.listenFailed(reason: String(describing: error))))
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

/// Checks a request and turns it into a hook event or an MCP message.
struct RequestHandler: Sendable {
    private static let log = DrakkarLog(.hooks)

    let gate: HookGate
    /// Reads the hooks and status lines in the order they were queued.
    let receiver: any HookReceiver
    let unexpandedMCPHeaders: AsyncStream<AgentKind>.Continuation
    let flowChecks: FlowCheckSource
    let workspaceReports: WorkspaceReportSource
    let agentEnvironments: AgentEnvironmentSource
    let mcp: MCPResponder
    let agents: AgentDefinitions
    let timing: HookServerTiming

    /// What to answer a request with.
    enum Reply: Sendable, Hashable {
        case status(HookStatus)
        /// A flow line's check; the reply is its decision, given within `deadline`.
        case flow(FlowCheckRequest, deadline: Duration)
        /// An agent's copy to give the copy list; the empty reply comes once it is copied, within `deadline`.
        case copy(AgentCopyPost, deadline: Duration)
        /// A wait for reports of the workspaces the agent in the pane `agentID` created; the reply holds
        /// them, or is empty by `deadline`.
        case reports(agentID: String, deadline: Duration)
        /// A hook of `agent` in the pane `agentID`; the reply may carry context for a session that starts, or
        /// refuse a file edit.
        case hook(agent: AgentKind, agentID: String?, body: Data)
        /// An MCP message of `agent` in the pane `agentID`; ``MCPResponder`` answers it, which may take as long as
        /// creating worktrees.
        case mcp(HTTPRequest, agent: AgentKind, agentID: String?)
        /// The status line input `body` of `agent` in the pane `agentID`; the reply is empty.
        case statusLine(agent: AgentKind, agentID: String?, body: Data)
        /// The plain secrets of the agent a shell's `claude` starts in the pane `agentID`, for a caller that
        /// ``HookCallerCheck`` finds in that pane.
        case env(agentID: String)
    }

    /// Admits or refuses a request by its head, before its body is read; a refusal is logged, and one that
    /// carries ``HookGate/unexpandedToken`` on `/mcp` is also said through `unexpandedMCPHeaders` with the agent
    /// that sent it, as that agent lost Drakkar's tools.
    func check(_ head: HTTPHead) -> Result<HookAdmission, HookRefusal> {
        let result = gate.check(method: head.method, target: head.path, header: head.header)
        guard case .failure(let refusal) = result else { return result }
        if let message = refusal.logMessage {
            Self.log.error(message)
        }
        if refusal.reason == .unexpandedToken, refusal.route == .mcp {
            unexpandedMCPHeaders.yield(refusal.agent)
        }
        return result
    }

    /// Returns what to answer a request its head's `admission` let through with.
    func handle(_ request: HTTPRequest, admission: HookAdmission) -> Reply {
        let agent = admission.agentID
        let kind = admission.agent
        switch admission.route {
        case .mcp:
            return .mcp(request, agent: kind, agentID: agent)
        case .flow:
            // Not a hook event of the agent: the line's own hook, so the receiver never sees it.
            return flowCheck(request, of: kind, agentID: agent)
        case .copy:
            guard let post = AgentCopyPost(json: request.body) else { return .status(.badRequest) }
            return .copy(post, deadline: timing.copyDeadline)
        case .reports:
            // Not a hook event either: the agent's Stop came to `/hook` on its own.
            return agent.map { .reports(agentID: $0, deadline: timing.reportWait) } ?? .status(.ok)
        case .env:
            return agent.map(Reply.env(agentID:)) ?? .status(.badRequest)
        case .statusLine:
            let usage = try? agents.speaking(kind).usage(statusLine: request.body)
            guard usage != nil else { return .status(.badRequest) }
            return .statusLine(agent: kind, agentID: agent, body: request.body)
        case .hook:
            return .hook(agent: kind, agentID: agent, body: request.body)
        }
    }

    /// The reply to a hook once the receiver read it in its turn (`read`): context for a starting session, the
    /// receiver's answer to a file edit, an empty reply for the rest; 400 for a body that is not a hook of the agent.
    func hookResponse(
        agent: AgentKind,
        agentID: String?,
        read: @Sendable () async -> AgentHookReading?
    ) async -> Data {
        guard let reading = await read() else {
            Self.log.error("Unreadable hook event")
            return HookStatus.badRequest.response
        }
        guard agentID != nil else { return HookStatus.ok.response }
        switch reading.reply {
        // The host gave a starting session its context as it read the hook, in order with the hooks before: the
        // reports it missed count as given there.
        case .context,
            // The host checked the edit against the agent's scope as it read the hook.
            .editCheck:
            return reading.output.map { HookStatus.ok.response(json: $0) } ?? HookStatus.ok.response
        case .empty:
            return HookStatus.ok.response
        }
    }

    /// A `/flow` request with its line, fingerprint and deadline from the query (``FlowCheckCall``); 400 without a
    /// line.
    func flowCheck(_ request: HTTPRequest, of agent: AgentKind, agentID: String?) -> Reply {
        guard let call = FlowCheckCall(uri: request.head.path) else { return .status(.badRequest) }
        return .flow(
            FlowCheckRequest(agent: agent, agentID: agentID, line: call.line, check: call.check, body: request.body),
            deadline: call.deadline
        )
    }
}

/// The secrets of a shell's `claude`, from the window, read by every connection.
final class AgentEnvironmentSource: Sendable {
    private static let log = DrakkarLog(.hooks)

    private let provider = Mutex<AgentEnvironmentProvider?>(nil)
    private let callers: HookCallerCheck

    init(callers: HookCallerCheck) {
        self.callers = callers
    }

    func set(_ provider: AgentEnvironmentProvider) {
        self.provider.withLock { $0 = provider }
    }

    /// The variables the shim sets itself, which a secret never takes the place of.
    private static let shimsOwn: Set<String> = ["NO_PROXY", "no_proxy"]

    /// The secrets of the agent in the pane `agentID` as lines a shell runs: `export NAME='value'`, each value
    /// quoted and each name an env name; empty until a provider is set and for a pane without a terminal; 403 for a
    /// caller from `peerPort` to `port` that runs outside the pane.
    func response(agentID: String, peerPort: UInt16?, port: UInt16?) async -> Data {
        guard let provider = provider.withLock({ $0 }), let session = await provider.paneSession(agentID) else {
            return HookStatus.ok.response
        }
        guard callers.admits(paneSession: session, peerPort: peerPort, port: port) else {
            Self.log.error("Secrets asked by a process outside the pane it named refused")
            return HookStatus.forbidden.response
        }
        let variables = await provider.secrets(agentID)
        let lines = variables.keys.sorted().compactMap { name -> String? in
            guard SecretReference.isValidName(name), !name.hasPrefix("DRAKKAR_"), !Self.shimsOwn.contains(name),
                let value = variables[name]
            else { return nil }
            return "export \(name)=\(ShellQuote.word(value))"
        }
        return HookStatus.ok.response(text: lines.map { $0 + "\n" }.joined())
    }
}

/// The flow check provider, this Mac's host, read by every connection.
final class FlowCheckSource: Sendable {
    private struct Provider {
        let call: FlowCheckProvider
    }

    private let provider = Mutex<Provider?>(nil)

    func set(_ provider: @escaping FlowCheckProvider) {
        self.provider.withLock { $0 = Provider(call: provider) }
    }

    /// The check's decision as the hook's JSON output; empty without a provider.
    func response(to request: FlowCheckRequest) async -> Data {
        guard let provider = provider.withLock({ $0 }), let output = await provider.call(request) else {
            return HookStatus.ok.response
        }
        return HookStatus.ok.response(json: output)
    }
}

/// The provider of workspace reports, this Mac's host, read by every connection.
final class WorkspaceReportSource: Sendable {
    private struct Provider {
        let call: WorkspaceReportsProvider
    }

    private let provider = Mutex<Provider?>(nil)

    func set(_ provider: @escaping WorkspaceReportsProvider) {
        self.provider.withLock { $0 = Provider(call: provider) }
    }

    /// The reports for the agent in the pane `agentID` as a plain-text reply once they are in, with what to
    /// call once it is written or not; empty when there are none to wait for, and without a provider.
    func response(agentID: String) async -> LongAnswer {
        guard let provider = provider.withLock({ $0 }), let answer = await provider.call(agentID) else {
            return LongAnswer(HookStatus.ok.response)
        }
        return LongAnswer(HookStatus.ok.response(text: answer.text), settle: answer.settle)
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

/// How long the hook server waits for requests and their answers.
package struct HookServerTiming: Sendable, Hashable {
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
    package static let reportWaitSeconds = HookAddress.reportWaitSeconds

    package init(
        copyDeadline: Duration = AgentCopyPost.deadline,
        reportWait: Duration = .seconds(reportWaitSeconds),
        relistenDelays: [Duration] = [.milliseconds(250), .seconds(1), .seconds(4), .seconds(15)]
    ) {
        self.copyDeadline = copyDeadline
        self.reportWait = reportWait
        self.relistenDelays = relistenDelays
    }
}

/// One accepted connection: reads a request, answers, closes.
private final class HookConnection: Sendable {
    /// How long a read MCP request may take to answer: `create_workspaces` adds worktrees.
    private static let toolTimeout = DispatchTimeInterval.seconds(120)
    /// How long a call of a connection may take: a command over SSH runs for many minutes, which only Claude Code's
    /// own limit on a silent call bounds (`MCPConfig.toolIdleLimit`).
    private static let connectionCallTimeout = DispatchTimeInterval.seconds(1800)
    private static let readSize = 64 * 1024

    private let connection: NWConnection
    private let handler: RequestHandler
    private let slot: HookSlot
    private let limits: HookLimits
    private let reader: Mutex<HTTPRequestReader>
    /// What the gate read from the head, set once the head is admitted.
    private let admission = Mutex<HookAdmission?>(nil)
    /// Set once an MCP request, a flow check, a copy or a wait for workspace reports is read, so the request
    /// timeout leaves its answer to the deadline of its own.
    private let answeringLong = Mutex(false)
    /// Set once a long answer is on its way, by its work or its deadline: the other sends nothing.
    private let answerClaimed = Mutex(false)
    /// The work of a long answer, cancelled when the connection ends before it is done.
    private let work = Mutex<Task<Void, Never>?>(nil)
    /// Set once the connection is cancelled.
    private let closed = Mutex(false)

    init(connection: NWConnection, handler: RequestHandler, slot: HookSlot, limits: HookLimits) {
        self.connection = connection
        self.handler = handler
        self.slot = slot
        self.limits = limits
        reader = Mutex(HTTPRequestReader(limits: limits))
    }

    func start(on queue: DispatchQueue) {
        let slot = self.slot
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .waiting:
                self?.close()
            case .cancelled:
                // Delivered once per connection, whatever ended it.
                slot.release()
                self?.work.withLock { $0 }?.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
        // A hook's reply not sent by then is dropped too; MCP calls, flow checks and copies have deadlines of their own.
        queue.asyncAfter(deadline: .now() + Self.dispatchInterval(limits.requestTimeout)) { [weak self] in
            guard let self, !self.answeringLong.withLock({ $0 }) else { return }
            self.close()
        }
        receive(on: queue)
    }

    /// Cancels the connection once, whichever way out comes first: the answer sent, a deadline, the caller gone.
    ///
    /// Each cancel of an `NWConnection` writes lines of its own to the system log.
    private func close() {
        let first = closed.withLock { closed in
            defer { closed = true }
            return !closed
        }
        if first { connection.cancel() }
    }

    private static func port(of endpoint: NWEndpoint?) -> UInt16? {
        guard case .hostPort(_, let port) = endpoint else { return nil }
        return port.rawValue
    }

    private static func dispatchInterval(_ duration: Duration) -> DispatchTimeInterval {
        let (seconds, attoseconds) = duration.components
        return .milliseconds(Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000))
    }

    private func receive(on queue: DispatchQueue) {
        // The pending receive keeps this object alive until the request is read or the connection ends.
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                switch self.reader.withLock({ $0.append(data, check: self.admit) }) {
                case .incomplete:
                    break
                case .complete(let request):
                    guard let admission = self.admission.withLock({ $0 }) else {
                        self.respond(HookStatus.badRequest.response)
                        return
                    }
                    self.answer(self.handler.handle(request, admission: admission), on: queue)
                    return
                case .failed(let status):
                    self.respond(status.response)
                    return
                }
            }
            if isComplete || error != nil {
                self.close()
            } else {
                self.receive(on: queue)
            }
        }
    }

    /// Lets a head the gate admits through, its slot moved to its route's pool; the status of a refusal, or 503
    /// when that pool is full.
    private func admit(_ head: HTTPHead) -> HookStatus? {
        switch handler.check(head) {
        case .failure(let refusal):
            return refusal.status
        case .success(let admitted):
            guard slot.move(to: admitted.pool) else { return .serviceUnavailable }
            admission.withLock { $0 = admitted }
            return nil
        }
    }

    private func answer(_ reply: RequestHandler.Reply, on queue: DispatchQueue) {
        switch reply {
        case .status(let status):
            respond(status.response)
        case .hook(let agent, let agentID, let body):
            let handler = self.handler
            // Queued here, on the serial queue, in the order the requests were read.
            let read = handler.receiver.queueHook(body, of: agent, agentID: agentID)
            Task {
                self.respond(await handler.hookResponse(agent: agent, agentID: agentID, read: read))
            }
        case .env(let agentID):
            let source = handler.agentEnvironments
            let peerPort = Self.port(of: connection.endpoint)
            let port = Self.port(of: connection.currentPath?.localEndpoint)
            Task { self.respond(await source.response(agentID: agentID, peerPort: peerPort, port: port)) }
        case .statusLine(let agent, let agentID, let body):
            let read = handler.receiver.queueStatusLine(body, of: agent, agentID: agentID)
            Task {
                await read()
                self.respond(HookStatus.ok.response)
            }
        case .mcp(let request, let agent, let agentID):
            answeringLong.withLock { $0 = true }
            // A call of a connection lasts as long as its command.
            let isConnectionCall = MCPProtocol.isCall(of: AutomationMCPTools.connectionCall, in: request.body)
            let limit = isConnectionCall ? Self.connectionCallTimeout : Self.toolTimeout
            queue.asyncAfter(deadline: .now() + limit) { [weak self] in
                self?.close()
            }
            let responder = handler.mcp
            let answer = Task {
                self.respond(await responder.response(to: request, of: agent, agentID: agentID))
            }
            guard isConnectionCall else { return }
            // An agent that dropped the call, or quit, stops its command rather than hold a slot for half an hour.
            work.withLock { $0 = answer }
            watchHangUp()
        case .flow(let request, let deadline):
            let source = handler.flowChecks
            answerLong(within: deadline, on: queue) { LongAnswer(await source.response(to: request)) }
        case .copy(let request, let deadline):
            let receiver = handler.receiver
            answerLong(within: deadline, on: queue, atDeadline: HookStatus.accepted.response) {
                let filled = await receiver.fillAgentCopy(request)
                return LongAnswer(filled ? HookStatus.ok.response : HookStatus.notFound.response)
            }
        case .reports(let agentID, let deadline):
            let source = handler.workspaceReports
            answerLong(within: deadline, on: queue, atDeadline: HookStatus.ok.response) {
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
                self.close()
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
                self.close()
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
                self.close()
            }
        )
    }
}
