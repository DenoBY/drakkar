import DrakkarLink
import DrakkarProtocol
import Foundation
import Network
import Synchronization

/// URLSession and not Network: only it tells the HTTP status and `Retry-After` of a refused upgrade.
package final class URLSessionRelaySocket: NSObject, RelaySocket {
    package enum Route: Sendable {
        case ofTheSystem
        case direct
        case through(ProxyConfiguration)
    }

    private enum Opening {
        case notAwaited
        case awaited(CheckedContinuation<RelayDialFailure?, Never>)
        case over(RelayDialFailure?)
    }

    private struct State {
        var opening = Opening.notAwaited
        var closeCode: UInt16?
        var isClosedHere = false
        var pulse: RelayPulse?
    }

    private static let largestMessage = 64 * 1024

    package var incoming: AsyncStream<RelaySocketEvent> { arrivals.elements }
    private let arrivals = Inbox<RelaySocketEvent>.ofSocket()
    private let completion: AsyncStream<Void>
    private let completed: AsyncStream<Void>.Continuation
    private let state = Mutex(State())
    private let task = Mutex<URLSessionWebSocketTask?>(nil)

    override init() {
        (completion, completed) = AsyncStream.makeStream()
    }

    package static func open(
        _ address: RelayAddress,
        room: RelayRoom,
        by route: Route = .ofTheSystem,
        within limit: Duration = .seconds(20),
        pulse: RelayPulse.Timing = RelayPulse.Timing()
    ) async throws(RelayDialFailure) -> URLSessionRelaySocket {
        guard let url = URL(string: address.url(of: room)) else { throw .unreachable }
        let configuration = URLSessionConfiguration.ephemeral
        // Until the upgrade only: an open WebSocket may be silent for longer.
        configuration.timeoutIntervalForRequest = limit / .seconds(1)
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        switch route {
        case .ofTheSystem: break
        case .direct: configuration.connectionProxyDictionary = [:]
        case .through(let proxy): configuration.proxyConfigurations = [proxy]
        }
        let socket = URLSessionRelaySocket()
        let session = URLSession(configuration: configuration, delegate: socket, delegateQueue: nil)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = largestMessage
        session.finishTasksAndInvalidate()
        if let failure = await socket.start(task) { throw failure }
        socket.serve(task, pulse: pulse)
        return socket
    }

    func start(_ task: URLSessionWebSocketTask) async -> RelayDialFailure? {
        self.task.withLock { $0 = task }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let early = state.withLock { state -> Opening in
                    defer { if case .notAwaited = state.opening { state.opening = .awaited(continuation) } }
                    return state.opening
                }
                if case .over(let failure) = early { return continuation.resume(returning: failure) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
            opened(.cancelled)
        }
    }

    private func serve(_ task: URLSessionWebSocketTask, pulse timing: RelayPulse.Timing) {
        let pulse = RelayPulse(timing) { [weak self] in
            task.sendPing { [weak self] error in if error == nil { self?.pulse?.heard() } }
        } silent: {
            task.cancel()
        }
        state.withLock { $0.pulse = pulse }
        pulse.start()
        Task {
            while let received = try? await task.receive() {
                pulse.heard()
                guard let message = RelaySocketMessage(received) else { continue }
                guard arrivals.put(message) else { break }
            }
            pulse.stop()
            task.cancel()
            for await _ in completion {}
            if let code = state.withLock({ $0.isClosedHere ? nil : $0.closeCode }) {
                _ = arrivals.put(.closed(code: code), byteCount: 0)
            }
            arrivals.finish()
        }
    }

    private var pulse: RelayPulse? { state.withLock { $0.pulse } }

    package func send(_ message: RelaySocketMessage) async throws(TransportClosed) {
        guard let task = task.withLock({ $0 }) else { throw TransportClosed() }
        do {
            switch message {
            case .text(let text): try await task.send(.string(text))
            case .bytes(let bytes): try await task.send(.data(Data(bytes)))
            }
        } catch {
            throw TransportClosed()
        }
    }

    package func checkNow(within patience: Duration) async {
        pulse?.beatNow(within: patience)
    }

    package func close() async {
        pulse?.stop()
        state.withLock { $0.isClosedHere = true }
        task.withLock { $0 }?.cancel(with: .normalClosure, reason: nil)
    }

    private func opened(_ failure: RelayDialFailure?) {
        let opening = state.withLock { state -> Opening in
            defer {
                switch state.opening {
                case .notAwaited, .awaited: state.opening = .over(failure)
                case .over: break
                }
            }
            return state.opening
        }
        if case .awaited(let continuation) = opening { continuation.resume(returning: failure) }
    }
}

extension RelaySocketMessage {
    fileprivate init?(_ message: URLSessionWebSocketTask.Message) {
        switch message {
        case .string(let text): self = .text(text)
        case .data(let data): self = .bytes(Array(data))
        @unknown default: return nil
        }
    }
}

extension URLSessionRelaySocket: URLSessionWebSocketDelegate {
    package func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        opened(nil)
    }

    package func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        state.withLock { $0.closeCode = UInt16(exactly: closeCode.rawValue) }
    }

    package func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        opened(Self.failure(error, answer: task.response as? HTTPURLResponse))
        completed.finish()
    }

    package func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }

    package func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        // Unanswered, the dial would wait for a password nobody types.
        (challenge.protectionSpace.isProxy() ? .cancelAuthenticationChallenge : .performDefaultHandling, nil)
    }

    private static func failure(_ error: (any Error)?, answer: HTTPURLResponse?) -> RelayDialFailure {
        if let answer, answer.statusCode != 101 {
            return .notUpgraded(
                status: answer.statusCode,
                retryAfterHeader: answer.value(forHTTPHeaderField: "Retry-After")
            )
        }
        guard let error = error as NSError? else { return .unreachable }
        // The proxy's 407, which reaches here as an errno under URLError's domain.
        if error.code == Int(EAUTH) { return .proxyRefused(status: 407) }
        return switch URLError.Code(rawValue: error.code) {
        case .timedOut: .timedOut
        case .cancelled: .cancelled
        case .userAuthenticationRequired: .proxyRefused(status: 407)
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            .notTrusted
        default: .unreachable
        }
    }
}
