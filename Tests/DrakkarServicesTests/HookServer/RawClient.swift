import Foundation
import Network
import Synchronization

/// A TCP connection to 127.0.0.1 that sends raw bytes, for requests no HTTP client would send.
final class RawClient: Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "dev.drakkar.tests.raw-client")

    init(port: Int) throws {
        guard let port = NWEndpoint.Port(rawValue: UInt16(port)) else { throw URLError(.badURL) }
        connection = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
    }

    deinit {
        connection.cancel()
    }

    /// Connects; throws when the connection fails.
    func open() async throws {
        let resumed = Mutex(false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.stateUpdateHandler = { [weak connection] state in
                let result: Result<Void, any Error>?
                switch state {
                case .ready: result = .success(())
                case .waiting(.posix(.EADDRINUSE)):
                    // Under many connections the system may pick a local port that is not free yet: not the server's no.
                    connection?.restart()
                    result = nil
                case .failed(let error), .waiting(let error): result = .failure(error)
                default: result = nil
                }
                guard let result, resumed.withLock({ Self.takeFirst(&$0) }) else { return }
                continuation.resume(with: result)
            }
            connection.start(queue: queue)
        }
    }

    /// True the first time it is called on `done`.
    private static func takeFirst(_ done: inout Bool) -> Bool {
        defer { done = true }
        return !done
    }

    func send(_ text: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(
                content: Data(text.utf8),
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

    /// Everything the server sends until it closes the connection.
    func readToEnd() async -> String {
        var received = Data()
        while true {
            let (data, done) = await receive()
            if let data {
                received.append(data)
            }
            if done {
                return String(bytes: received, encoding: .utf8) ?? ""
            }
        }
    }

    /// The next bytes, and whether the connection has ended.
    private func receive() async -> (Data?, Bool) {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                continuation.resume(returning: (data, isComplete || error != nil))
            }
        }
    }

    func close() {
        connection.cancel()
    }
}
