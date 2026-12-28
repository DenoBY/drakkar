import DrakkarLink
import DrakkarModel

package protocol RelayNetwork: Sendable {
    /// Never goes around a proxy that fails. Cancelled, it ends soon and leaves no socket.
    func open(
        _ address: RelayAddress,
        room: RoomNumber,
        through proxy: AgentProxy?
    ) async throws(RelayDialFailure) -> any RelaySocket

    func changes() -> AsyncStream<Void>
}

package struct NoRelayNetwork: RelayNetwork {
    package init() {}

    package func open(
        _ address: RelayAddress,
        room: RoomNumber,
        through proxy: AgentProxy?
    ) async throws(RelayDialFailure) -> any RelaySocket {
        throw .unreachable
    }

    package func changes() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
}
