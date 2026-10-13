import DrakkarCore
import Foundation
import Network
import Synchronization
import os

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
}

/// Why the hook server is not running.
package enum HookServerError: Error, Sendable, Hashable {
    case listenFailed(reason: String)
}

/// `HookServer` on HTTP over TCP on 127.0.0.1, at a port the system picks.
///
/// A request is accepted only with the token in `X-Drakkar-Token`, so other local processes cannot
/// fake agent status. Every request gets an empty reply: Drakkar watches, it never decides.
package actor LocalHookServer: HookServer {
    private static let log = Logger(subsystem: "dev.drakkar", category: "hooks")

    package nonisolated let events: AsyncStream<HookEvent>
    private let continuation: AsyncStream<HookEvent>.Continuation
    private let token: String
    private let slots: ConnectionSlots
    private let queue = DispatchQueue(label: "dev.drakkar.hooks")
    private var listener: NWListener?
    private var endpoint: HookEndpoint?
    private var stopped = false

    /// Creates a stopped server.
    ///
    /// - Parameters:
    ///   - token: Secret the requests must carry; a fresh random one by default.
    ///   - maxConnections: Connections served at once; more are closed as they arrive.
    package init(token: String = LocalHookServer.makeToken(), maxConnections: Int = 32) {
        self.token = token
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
        let handler = RequestHandler(token: token, continuation: continuation)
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
        guard let url = URL(string: "http://127.0.0.1:\(port)/hook") else {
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

/// Checks a request and turns it into a hook event.
struct RequestHandler: Sendable {
    private static let log = Logger(subsystem: "dev.drakkar", category: "hooks")

    let token: String
    let continuation: AsyncStream<HookEvent>.Continuation

    /// Refuses a request by its head, before its body is read.
    ///
    /// - Returns: The status to answer with, `nil` when the body may be read.
    func check(_ head: HTTPHead) -> HTTPStatus? {
        guard head.method == "POST" else { return .methodNotAllowed }
        guard let sent = head.header(HookSettings.tokenHeader), Self.constantTimeEqual(sent, token) else {
            Self.log.error("Hook request without a valid token refused")
            return .unauthorized
        }
        return nil
    }

    /// Publishes the event in a request that passed `check(_:)` and returns the status to answer with.
    func handle(_ request: HTTPRequest) -> HTTPStatus {
        let agent = request.header(HookSettings.agentHeader).flatMap { $0.isEmpty ? nil : $0 }
        do {
            continuation.yield(try HookEvent(json: request.body, agentID: agent))
            return .ok
        } catch {
            Self.log.error("Unreadable hook event: \(String(describing: error), privacy: .public)")
            return .badRequest
        }
    }

    /// Compares without stopping at the first difference, so timing does not reveal the token.
    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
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
    /// A hook that sends nothing for this long is dropped.
    private static let requestTimeout = DispatchTimeInterval.seconds(10)
    private static let readSize = 64 * 1024

    private let connection: NWConnection
    private let handler: RequestHandler
    private let slots: ConnectionSlots
    private let reader: Mutex<HTTPRequestReader>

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
            self?.connection.cancel()
        }
        receive()
    }

    private func receive() {
        // The pending receive keeps this object alive until the request is read or the connection ends.
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                switch self.reader.withLock({ $0.append(data) }) {
                case .incomplete:
                    break
                case .complete(let request):
                    self.respond(self.handler.handle(request))
                    return
                case .failed(let status):
                    self.respond(status)
                    return
                }
            }
            if isComplete || error != nil {
                self.connection.cancel()
            } else {
                self.receive()
            }
        }
    }

    private func respond(_ status: HTTPStatus) {
        connection.send(
            content: status.response,
            isComplete: true,
            completion: .contentProcessed { _ in
                self.connection.cancel()
            }
        )
    }
}
