import DrakkarModel
import Foundation
import Network
import Synchronization

/// `HookServer` on HTTP over TCP on 127.0.0.1, at a port the system picks.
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
    private let relistenDelays: [Duration]
    private let queue = DispatchQueue(label: "dev.drakkar.hooks")
    private var listener: NWListener?
    private var endpoint: HookEndpoint?
    private var stopped = false

    package init(
        receiver: any HookReceiver,
        token: String = HookGate.makeToken(),
        limits: HookLimits = .standard,
        relistenDelays: [Duration] = [.milliseconds(250), .seconds(1), .seconds(4), .seconds(15)]
    ) {
        self.receiver = receiver
        self.token = token
        self.relistenDelays = relistenDelays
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
            throw .listenFailed(reason: Self.reason(of: error))
        }
        let handler = HookRequestHandler(
            gate: HookGate(token: token, routes: receiver.routes, agents: receiver.agents),
            receiver: receiver,
            unexpandedMCPHeaders: unexpandedSink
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
        receiver.provideMCPTools(handler)
    }

    package func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) async {
        receiver.provideAgentEnvironment(provider)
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
            for delay in relistenDelays {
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

    // Network's error says its words only as an errno: ErrorText alone reads it as unknown.
    private static func reason(of error: any Error) -> String {
        if case .posix(let code)? = error as? NWError { return ErrorText.of(errno: code.rawValue) }
        log.error("Hook server's listener failed", error: error)
        return ErrorText.of(error)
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
                    finish(.failure(.listenFailed(reason: Self.reason(of: error))))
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
