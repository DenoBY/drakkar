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
    /// - Returns: The URL and token to put into the hook settings and the agents' environment.
    /// - Throws: `HookServerError.listenFailed`.
    func start() async throws(HookServerError) -> HookEndpoint

    /// Stops listening; `events` ends.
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
    private let queue = DispatchQueue(label: "dev.drakkar.hooks")
    private var listener: NWListener?
    private var endpoint: HookEndpoint?

    /// Creates a stopped server.
    ///
    /// - Parameter token: Secret the requests must carry; a fresh random one by default.
    package init(token: String = LocalHookServer.makeToken()) {
        self.token = token
        (events, continuation) = AsyncStream.makeStream(of: HookEvent.self, bufferingPolicy: .bufferingNewest(1024))
    }

    deinit {
        listener?.cancel()
        continuation.finish()
    }

    /// A random 32-byte token in hex.
    package static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    package func start() async throws(HookServerError) -> HookEndpoint {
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
        listener.newConnectionHandler = { connection in
            HookConnection(connection: connection, handler: handler).start(on: queue)
        }
        let port = try await Self.waitUntilReady(listener, on: queue)
        // Re-check after await: a concurrent start() may have finished first.
        if let endpoint {
            listener.cancel()
            return endpoint
        }
        guard let url = URL(string: "http://127.0.0.1:\(port)/hook") else {
            listener.cancel()
            throw .listenFailed(reason: "no URL for port \(port)")
        }
        let endpoint = HookEndpoint(url: url, token: token)
        self.listener = listener
        self.endpoint = endpoint
        Self.log.info("Hook server listening on port \(port, privacy: .public)")
        return endpoint
    }

    package func stop() {
        listener?.cancel()
        listener = nil
        endpoint = nil
        continuation.finish()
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

    /// Publishes the event in `request` and returns the status to answer with.
    func handle(_ request: HTTPRequest) -> HTTPStatus {
        guard request.method == "POST" else { return .methodNotAllowed }
        guard let sent = request.header(HookSettings.tokenHeader), Self.constantTimeEqual(sent, token) else {
            Self.log.error("Hook request without a valid token refused")
            return .forbidden
        }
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

/// One accepted connection: reads a request, answers, closes.
private final class HookConnection: Sendable {
    /// A hook that sends nothing for this long is dropped.
    private static let requestTimeout = DispatchTimeInterval.seconds(10)
    private static let readSize = 64 * 1024

    private let connection: NWConnection
    private let handler: RequestHandler
    private let reader = Mutex(HTTPRequestReader())

    init(connection: NWConnection, handler: RequestHandler) {
        self.connection = connection
        self.handler = handler
    }

    func start(on queue: DispatchQueue) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .waiting:
                self?.connection.cancel()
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
