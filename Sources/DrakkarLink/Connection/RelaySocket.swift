import DrakkarProtocol

/// An open WebSocket: the address, TLS, the proxy and the pings are the platform's.
package protocol RelaySocket: Sendable {
    /// In order, for one consumer. It finishes however the socket closes: by the relay, after `closed` with its code, by
    /// this side, by a ping nobody answered, or after `overflowed`.
    var incoming: AsyncStream<RelaySocketEvent> { get }

    /// Returns once the socket took the message; a socket with much unsent makes its caller wait.
    func send(_ message: RelaySocketMessage) async throws(TransportClosed)

    /// Pings now, not at the next turn: without an answer within `patience` `incoming` finishes.
    func checkNow(within patience: Duration) async

    /// Closes at once; a `send` that waits ends.
    func close() async
}

extension RelaySocket {
    package func checkNow() async { await checkNow(within: HurriedReturn.patience) }
}

package enum RelaySocketMessage: Sendable, Hashable {
    case text(String)
    case bytes([UInt8])

    var byteCount: Int {
        switch self {
        case .text(let text): text.utf8.count
        case .bytes(let bytes): bytes.count
        }
    }
}

package enum RelaySocketEvent: Sendable, Hashable {
    case message(RelaySocketMessage)
    case closed(code: UInt16)
    case overflowed
}
