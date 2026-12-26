import Foundation
import Network
import Synchronization

package struct UnixSocketDialer: Sendable {
    package init() {}

    /// What `sockaddr_un.sun_path` holds before its closing zero.
    private static let longestPath = 103

    /// Connects to the socket at `path`; one that is missing or that nobody listens on throws at once.
    ///
    /// - Throws: `NWError`, `POSIXError` for a path too long for a socket, or `CancellationError` when the task was
    ///   cancelled.
    package func link(to path: String) async throws -> UnixSocketLink {
        // Network traps on such a path instead of failing the connection.
        guard path.utf8.count <= Self.longestPath else { throw POSIXError(.ENAMETOOLONG) }
        let link = UnixSocketLink(path: path)
        try await link.open()
        return link
    }
}

/// The raw bytes of one connection to a Unix socket.
package final class UnixSocketLink: Sendable {
    private enum Opening {
        case notStarted
        case waiting(CheckedContinuation<Void, any Error>)
        case settled(Result<Void, any Error>)
    }

    private static let readSize = 64 * 1024

    private let connection: NWConnection
    private let opening = Mutex(Opening.notStarted)
    private let closed = Mutex(false)
    private let isAtEnd = Mutex(false)

    fileprivate init(path: String) {
        connection = NWConnection(to: .unix(path: path), using: .tcp)
    }

    deinit {
        close()
    }

    fileprivate func open() async throws {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.settle(.success(()))
            // A Unix socket nobody listens on leaves the connection waiting for a change of network. An open one fails
            // when the other end closes: cancelled then, it would lose the bytes not read yet.
            case .failed(let error), .waiting(let error):
                if self?.settle(.failure(error)) == true { self?.close() }
            case .cancelled:
                self?.settle(.failure(CancellationError()))
            default:
                break
            }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let settled = opening.withLock { opening -> Result<Void, any Error>? in
                    if case .settled(let result) = opening { return result }
                    opening = .waiting(continuation)
                    return nil
                }
                if let settled {
                    continuation.resume(with: settled)
                } else {
                    connection.start(queue: DispatchQueue(label: "dev.drakkar.unix-socket"))
                }
            }
        } onCancel: {
            settle(.failure(CancellationError()))
            close()
        }
    }

    package func write(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(
                content: Data(bytes),
                completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            )
        }
    }

    /// The next bytes, `nil` once the other end closed.
    ///
    /// Cancelling the task closes the connection and throws `CancellationError`.
    package func read() async throws -> [UInt8]? {
        guard !isAtEnd.withLock({ $0 }) else { return nil }
        let received = await withTaskCancellationHandler {
            await receive()
        } onCancel: {
            close()
        }
        // A closed connection ends a waiting read as the other end's close does, without an error.
        if case .success(.some) = received {} else { try Task.checkCancellation() }
        return try received.get()
    }

    // Each cancel of an `NWConnection` writes lines of its own to the system log: only the first cancels.
    package func close() {
        let isFirst = closed.withLock { closed in
            defer { closed = true }
            return !closed
        }
        if isFirst { connection.cancel() }
    }

    /// Ends the opening with `result`; false when it had ended.
    @discardableResult
    private func settle(_ result: Result<Void, any Error>) -> Bool {
        let waiting = opening.withLock { opening -> CheckedContinuation<Void, any Error>? in
            if case .settled = opening { return nil }
            defer { opening = .settled(result) }
            guard case .waiting(let continuation) = opening else { return nil }
            return continuation
        }
        waiting?.resume(with: result)
        return waiting != nil
    }

    private func receive() async -> Result<[UInt8]?, NWError> {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { data, _, isEnd, error in
                if isEnd { self.isAtEnd.withLock { $0 = true } }
                if let data, !data.isEmpty {
                    continuation.resume(returning: .success(Array(data)))
                } else if let error {
                    continuation.resume(returning: .failure(error))
                } else {
                    continuation.resume(returning: .success(nil))
                }
            }
        }
    }
}
