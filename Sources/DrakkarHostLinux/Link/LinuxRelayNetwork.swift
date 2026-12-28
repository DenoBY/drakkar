import DrakkarHost
import DrakkarLink
import DrakkarModel

struct LinuxRelayNetwork: RelayNetwork {
    func open(
        _ address: RelayAddress,
        room: RoomNumber,
        through proxy: AgentProxy?
    ) async throws(RelayDialFailure) -> any RelaySocket {
        try await RelayDial(
            address: address,
            room: room,
            proxy: proxy?.taking(address.url(of: room)),
            roots: RootCertificates.file()
        ).open()
    }

    /// Linux tells nothing: the pings notice a changed network, and no pause is longer than a minute.
    func changes() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
}
