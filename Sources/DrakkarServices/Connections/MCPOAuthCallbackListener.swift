import DrakkarModel
import Foundation
import Network
import Synchronization

/// The one-time listener on 127.0.0.1 that the browser brings a sign-in back to.
///
/// Anyone on this Mac can reach the port, so it answers only `GET /callback` with the sign-in's `state`; anything else
/// gets a 404 and the wait goes on. It takes a few connections at a time and a few dozen in all, each with a short
/// head and a short time, and stops at its answer, at its limit or when closed.
final class MCPOAuthCallbackListener: Sendable {
    static let headLimit = 8 * 1024
    static let openLimit = 8
    static let connectionLimit = 64
    static let connectionTime = DispatchTimeInterval.seconds(10)

    /// The connections it took, and whether one brought the answer.
    private final class Counter: Sendable {
        private struct Counts {
            var open = 0
            var total = 0
            var answered = false
        }

        private let counts = Mutex(Counts())

        /// Takes a connection, `false` past the limits or after the answer.
        func admit() -> Bool {
            counts.withLock { counts in
                guard !counts.answered, counts.open < MCPOAuthCallbackListener.openLimit,
                    counts.total < MCPOAuthCallbackListener.connectionLimit
                else { return false }
                counts.open += 1
                counts.total += 1
                return true
            }
        }

        func closed() {
            counts.withLock { $0.open -= 1 }
        }

        /// Takes the answer, `false` when another connection brought it first.
        func answer() -> Bool {
            counts.withLock { counts in
                defer { counts.answered = true }
                return !counts.answered
            }
        }
    }

    /// The port it listens on.
    let port: Int
    /// The sign-in's `state`, which the browser must bring back.
    let state: String

    private let listener: NWListener
    private let callbacks: AsyncStream<MCPOAuthCallback>
    private let delivery: AsyncStream<MCPOAuthCallback>.Continuation

    private init(
        listener: NWListener,
        port: Int,
        state: String,
        callbacks: AsyncStream<MCPOAuthCallback>,
        delivery: AsyncStream<MCPOAuthCallback>.Continuation
    ) {
        self.listener = listener
        self.port = port
        self.state = state
        self.callbacks = callbacks
        self.delivery = delivery
    }

    deinit {
        close()
    }

    /// Starts listening.
    ///
    /// - Parameters:
    ///   - port: The port, `nil` for any free one.
    ///   - state: The sign-in's `state`, which the browser must bring back.
    /// - Returns: The listener.
    /// - Throws: `MCPSignInError.noListener`, also when the port is taken.
    static func start(port: Int?, state: String) async throws(MCPSignInError) -> MCPOAuthCallbackListener {
        let parameters = NWParameters.tcp
        let wanted = port.flatMap { NWEndpoint.Port(rawValue: UInt16(clamping: $0)) } ?? .any
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: wanted)
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw .noListener(reason: words(of: error))
        }
        let queue = DispatchQueue(label: "dev.drakkar.sign-in-callback")
        let (callbacks, delivery) = AsyncStream.makeStream(
            of: MCPOAuthCallback.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        let counts = Counter()
        listener.newConnectionHandler = { connection in
            serve(connection, on: queue, counts: counts) { head in
                let callback = target(in: head).flatMap { MCPOAuthCallback.parse(target: $0, state: state) }
                guard let callback, counts.answer() else {
                    answer(connection, status: "404 Not Found", text: "Not found.")
                    return
                }
                switch callback {
                case .code:
                    answer(connection, status: "200 OK", text: "Drakkar has the sign-in. You can close this tab.")
                case .refused:
                    answer(connection, status: "200 OK", text: "The sign-in didn't go through. Drakkar says why.")
                }
                delivery.yield(callback)
                delivery.finish()
            }
        }
        let result = await ready(listener, on: queue)
        guard case .success = result, let bound = listener.port?.rawValue else {
            listener.cancel()
            if case .failure(let error) = result { throw .noListener(reason: words(of: error)) }
            throw .noListener(reason: "no port")
        }
        return MCPOAuthCallbackListener(
            listener: listener,
            port: Int(bound),
            state: state,
            callbacks: callbacks,
            delivery: delivery
        )
    }

    /// Waits for the browser.
    ///
    /// - Parameter limit: How long the user has.
    /// - Returns: What it brought back, `nil` when the time ran out or the wait was cancelled.
    func callback(within limit: Duration) async -> MCPOAuthCallback? {
        let callbacks = callbacks
        let got = await TimeLimit.run(within: limit) { () async -> MCPOAuthCallback? in
            var iterator = callbacks.makeAsyncIterator()
            return await iterator.next()
        }
        return got ?? nil
    }

    /// Stops listening.
    func close() {
        listener.cancel()
        delivery.finish()
    }

    /// Serves one connection within the limits: its head goes to `handle`.
    private static func serve(
        _ connection: NWConnection,
        on queue: DispatchQueue,
        counts: Counter,
        handle: @escaping @Sendable (Data) -> Void
    ) {
        guard counts.admit() else {
            connection.cancel()
            return
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed: connection.cancel()
            case .cancelled: counts.closed()
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + connectionTime) { connection.cancel() }
        readHead(connection, Data(), then: handle)
    }

    /// The words for a failure of the listener: a POSIX one's `strerror`, such as `Address already in use`.
    private static func words(of error: any Error) -> String {
        if case .posix(let code) = error as? NWError { return ErrorText.of(errno: code.rawValue) }
        return ErrorText.of(error)
    }

    /// Starts `listener` and waits until it listens or cannot.
    private static func ready(_ listener: NWListener, on queue: DispatchQueue) async -> Result<Void, NWError> {
        let waiting = Mutex<CheckedContinuation<Result<Void, NWError>, Never>?>(nil)
        return await withCheckedContinuation { continuation in
            waiting.withLock { $0 = continuation }
            listener.stateUpdateHandler = { state in
                let result: Result<Void, NWError>
                switch state {
                case .ready: result = .success(())
                case .failed(let error), .waiting(let error): result = .failure(error)
                default: return
                }
                waiting.withLock { $0.take() }?.resume(returning: result)
            }
            listener.start(queue: queue)
        }
    }

    private static func readHead(
        _ connection: NWConnection,
        _ head: Data,
        then done: @escaping @Sendable (Data) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: headLimit) { chunk, _, isComplete, error in
            var head = head
            if let chunk { head.append(chunk) }
            if head.firstRange(of: Data("\r\n\r\n".utf8)) != nil {
                done(head)
            } else if head.count > headLimit || isComplete || error != nil {
                connection.cancel()
            } else {
                readHead(connection, head, then: done)
            }
        }
    }

    /// The target in the first line of a GET request, `nil` for any other request.
    private static func target(in head: Data) -> String? {
        guard let end = head.firstRange(of: Data("\r\n".utf8)),
            let line = String(bytes: head[head.startIndex..<end.lowerBound], encoding: .utf8)
        else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", parts[2].hasPrefix("HTTP/1.") else { return nil }
        return String(parts[1])
    }

    private static func answer(_ connection: NWConnection, status: String, text: String) {
        let page = """
            <!doctype html><html><head><meta charset="utf-8"><title>Drakkar</title></head>\
            <body style="font: 15px -apple-system, sans-serif; margin: 4em auto; max-width: 30em">\
            <p>\(text)</p></body></html>
            """
        let body = Data(page.utf8)
        let head =
            "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
