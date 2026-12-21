import DrakkarModel
import Foundation
import os

/// A byte pipe to a JSON-RPC peer; lets the connection run over a server's stdio or an in-memory fake.
protocol RPCTransport: Sendable {
    /// Bytes from the peer in arrival order; finishes when the peer closes its output.
    var incoming: AsyncStream<Data> { get }
    /// Queues bytes for the peer without waiting; bytes reach it in call order.
    ///
    /// A failed write is not reported here: a peer that cannot take input is gone, and the
    /// reader sees its output close.
    func enqueue(_ data: Data)
}

/// A notification from the server.
struct RPCNotification: Sendable {
    var method: String
    var params: JSONValue?
}

/// The write side of a connection, usable without an actor hop.
///
/// Frames go to the transport synchronously in call order, so a caller that sends `didChange`
/// and then a request from one isolation domain is guaranteed the server sees them in that order.
final class RPCOutbox: Sendable {
    private let transport: any RPCTransport
    private let closedReason = OSAllocatedUnfairLock<LSPError?>(initialState: nil)

    init(transport: any RPCTransport) {
        self.transport = transport
    }

    /// Encodes and enqueues a message.
    ///
    /// - Throws: The close reason once the connection is closed, `LSPError.protocolViolation`
    ///   when the message cannot be encoded.
    func send(_ message: RPCMessage) throws {
        if let reason = closedReason.withLock({ $0 }) { throw reason }
        let frame: Data
        do {
            frame = try message.frame()
        } catch {
            throw LSPError.protocolViolation("cannot encode message: \(ErrorText.of(error))")
        }
        transport.enqueue(frame)
    }

    func close(_ reason: LSPError) {
        closedReason.withLock { current in
            if current == nil { current = reason }
        }
    }
}

/// JSON-RPC 2.0 over a byte transport: request ids, responses, cancellation and server requests.
///
/// Notifications (`$/progress`, diagnostics) arrive between responses at any time, so a reader
/// task consumes the transport continuously and hands them to `notifications`.
actor RPCConnection {
    /// Answers a server request that is not in the acknowledge table; `nil` means "method not found".
    typealias RequestHandler = @Sendable (_ method: String, _ params: JSONValue?) -> JSONValue?

    /// Server requests that need only an empty answer.
    ///
    /// Without one, gopls and intelephense wait forever and silently stop indexing.
    static let acknowledged: [String: JSONValue] = [
        "window/workDoneProgress/create": .null,
        "client/registerCapability": .null,
        "client/unregisterCapability": .null,
        "workspace/codeLens/refresh": .null,
        "workspace/diagnostic/refresh": .null,
        "workspace/inlayHint/refresh": .null,
        "workspace/applyEdit": ["applied": false],
    ]

    nonisolated let notifications: AsyncStream<RPCNotification>
    private let notificationSink: AsyncStream<RPCNotification>.Continuation
    private let transport: any RPCTransport
    private let outbox: RPCOutbox
    private let handleRequest: RequestHandler
    private var decoder = RPCFrameDecoder()
    private var nextID = 0
    private var pending: [RPCRequestID: Pending] = [:]
    private var closedReason: LSPError?
    private var readTask: Task<Void, Never>?
    private static let log = DrakkarLog(.editor)

    private struct Pending {
        var method: String
        var continuation: CheckedContinuation<JSONValue, any Error>
        var timeout: Task<Void, Never>?
    }

    init(transport: any RPCTransport, handleRequest: @escaping RequestHandler) {
        self.transport = transport
        self.outbox = RPCOutbox(transport: transport)
        self.handleRequest = handleRequest
        (notifications, notificationSink) = AsyncStream.makeStream(of: RPCNotification.self)
    }

    /// Starts reading the transport; call once.
    func start() {
        guard readTask == nil else { return }
        let incoming = transport.incoming
        readTask = Task { [weak self] in
            for await chunk in incoming {
                guard let self else { return }
                await self.receive(chunk)
            }
            await self?.close(.serverExited("language server closed its output"))
        }
    }

    /// Sends a request and waits for its result.
    ///
    /// Cancelling the calling task sends `$/cancelRequest` and throws `CancellationError` at
    /// once: the answer is stale by then, typically because typing moved on.
    ///
    /// - Parameters:
    ///   - method: The LSP method.
    ///   - params: The parameters, if any.
    ///   - timeout: How long to wait; on expiry the request is cancelled on the server too.
    /// - Returns: The `result` member of the response.
    /// - Throws: `LSPError`, or `CancellationError` when the task was cancelled.
    func request(_ method: String, params: JSONValue?, timeout: Duration?) async throws -> JSONValue {
        if let closedReason { throw closedReason }
        nextID += 1
        let id = RPCRequestID.number(nextID)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var entry = Pending(method: method, continuation: continuation)
                if let timeout {
                    entry.timeout = Task { [weak self] in
                        guard (try? await Task.sleep(for: timeout)) != nil else { return }
                        await self?.abandon(id, error: LSPError.timedOut(method: method))
                    }
                }
                pending[id] = entry
                do {
                    try outbox.send(.request(id: id, method: method, params: params))
                } catch {
                    abandon(id, error: error, notify: false)
                }
            }
        } onCancel: {
            Task { await self.abandon(id, error: CancellationError()) }
        }
    }

    /// Enqueues a notification without waiting, in call order relative to other sends.
    ///
    /// - Throws: `LSPError` when the connection is closed or the parameters cannot be encoded.
    nonisolated func notify(_ method: String, params: JSONValue?) throws {
        try outbox.send(.notification(method: method, params: params))
    }

    /// Fails every waiting request and stops reading; later calls throw `reason`.
    func close(_ reason: LSPError) {
        guard closedReason == nil else { return }
        closedReason = reason
        outbox.close(reason)
        readTask?.cancel()
        notificationSink.finish()
        let waiting = pending
        pending.removeAll()
        for entry in waiting.values {
            entry.timeout?.cancel()
            entry.continuation.resume(throwing: reason)
        }
    }

    /// Whether the connection was closed.
    var isClosed: Bool { closedReason != nil }

    // MARK: - Internals

    /// Stops waiting for a request; only the first of response, cancellation, timeout or close wins.
    private func abandon(_ id: RPCRequestID, error: any Error, notify: Bool = true) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.timeout?.cancel()
        entry.continuation.resume(throwing: error)
        if notify, closedReason == nil {
            // Best effort: a server that cannot take the notification has nothing left to cancel.
            try? self.notify("$/cancelRequest", params: ["id": id.json])
        }
    }

    private func receive(_ chunk: Data) {
        decoder.append(chunk)
        while closedReason == nil {
            do {
                guard let message = try decoder.nextMessage() else { return }
                dispatch(message)
            } catch .malformedBody(let reason, let cause) {
                // The frame boundaries are intact, so the stream goes on after a bad body.
                if let cause {
                    Self.log.error("dropped a malformed language server message", logged: cause, context: reason)
                } else {
                    Self.log.error("dropped a malformed language server message", detail: reason)
                }
            } catch {
                close(.protocolViolation(ErrorText.of(error)))
            }
        }
    }

    private func dispatch(_ message: RPCMessage) {
        switch message {
        case .response(let id, let result):
            guard let entry = pending.removeValue(forKey: id) else { return }
            entry.timeout?.cancel()
            switch result {
            case .success(let value): entry.continuation.resume(returning: value)
            case .failure(let error):
                entry.continuation.resume(throwing: LSPError.response(method: entry.method, error: error))
            }
        case .notification(let method, let params):
            notificationSink.yield(RPCNotification(method: method, params: params))
        case .request(let id, let method, let params):
            let result: Result<JSONValue, RPCResponseError>
            if let answer = Self.acknowledged[method] {
                result = .success(answer)
            } else if let answer = handleRequest(method, params) {
                result = .success(answer)
            } else {
                result = .failure(
                    RPCResponseError(code: RPCResponseError.methodNotFound, message: "\(method) not supported")
                )
            }
            // The answer is plain JSON built here, so encoding cannot fail; a closed connection has
            // nobody left to answer.
            try? outbox.send(.response(id: id, result: result))
        }
    }
}
