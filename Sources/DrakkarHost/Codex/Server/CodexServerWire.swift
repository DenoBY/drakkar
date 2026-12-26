import DrakkarModel
import Synchronization

/// The raw bytes of one connection to a socket of this machine.
package protocol CodexByteLink: Sendable {
    /// Writes may overlap, with each other and with a read: the bytes of each go out whole.
    func write(_ bytes: [UInt8]) async throws
    /// The next bytes, `nil` once the other end closed.
    ///
    /// ``close()`` and cancelling the task end a waiting read.
    func read() async throws -> [UInt8]?
    func close()
}

package protocol CodexServerDialing: Sendable {
    func connect(to path: String) async throws -> any CodexByteLink
}

/// Text messages over one connection.
package protocol CodexServerWire: Sendable {
    func send(_ text: String) async throws
    /// The next message, `nil` once either end closed the connection; for one reader at a time.
    func next() async throws -> String?
    func close()
}

package enum CodexWireError: Error, Sendable, Hashable {
    /// The server answered the upgrade with this status line.
    case refusedUpgrade(String)
    case malformed(String)
    case tooLarge
    case closed
    /// ``CodexServerWire/next()`` was called while another call waits.
    case alreadyReading
}

extension CodexWireError: UserFacingError {
    package var sentence: String {
        switch self {
        case .refusedUpgrade(let answer): "The Codex server refused the connection: \(answer)"
        case .malformed(let reason): "The Codex server sent \(reason)."
        case .tooLarge: "The Codex server sent a message that is too large."
        case .closed: "The connection to the Codex server is closed."
        case .alreadyReading: "The connection to the Codex server is already being read."
        }
    }
}

/// A WebSocket client over a byte link: `NWProtocolWebSocket` does not work over a Unix socket.
package actor CodexWebSocketWire: CodexServerWire {
    private let link: any CodexByteLink
    private var reader: WebSocketReader
    private var isReading = false
    private let ended = Mutex(false)

    private init(link: any CodexByteLink, reader: WebSocketReader) {
        self.link = link
        self.reader = reader
    }

    /// Asks the server for a WebSocket on `link`, which is closed when that fails.
    ///
    /// It waits for the answer without a limit: a caller that needs one cancels the task.
    package static func open(_ link: any CodexByteLink) async throws -> CodexWebSocketWire {
        do {
            var reader = WebSocketReader()
            try await link.write(WebSocketRequest.upgrade())
            while try !reader.takeUpgrade() {
                guard let bytes = try await link.read() else { throw CodexWireError.closed }
                reader.append(bytes)
            }
            return CodexWebSocketWire(link: link, reader: reader)
        } catch {
            link.close()
            throw error
        }
    }

    package func send(_ text: String) async throws {
        guard !isEnded else { throw CodexWireError.closed }
        do {
            try await link.write(WebSocketRequest.text(text))
        } catch {
            throw isEnded ? CodexWireError.closed : error
        }
    }

    package func next() async throws -> String? {
        guard !isEnded else { return nil }
        guard !isReading else { throw CodexWireError.alreadyReading }
        isReading = true
        defer { isReading = false }
        do {
            return try await nextMessage()
        } catch {
            guard !isEnded else { return nil }
            close()
            throw error
        }
    }

    package nonisolated func close() {
        ended.withLock { $0 = true }
        link.close()
    }

    private nonisolated var isEnded: Bool { ended.withLock { $0 } }

    private func nextMessage() async throws -> String? {
        while true {
            switch try reader.next() {
            case .message(let text):
                return text
            case .ping(let payload):
                try await link.write(WebSocketRequest.pong(payload))
            case .close(let payload):
                try? await link.write(WebSocketRequest.close(payload))
                close()
                return nil
            case nil:
                guard let bytes = try await link.read() else {
                    close()
                    return nil
                }
                reader.append(bytes)
            }
        }
    }
}
