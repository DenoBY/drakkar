import DrakkarHost
import DrakkarLink
import DrakkarLinkDarwin
import DrakkarModel
import Foundation
import Network

struct DarwinRelayNetwork: RelayNetwork {
    let networkChanges: @Sendable () -> AsyncStream<Void>

    func open(
        _ address: RelayAddress,
        room: RoomNumber,
        through proxy: AgentProxy?
    ) async throws(RelayDialFailure) -> any RelaySocket {
        try await URLSessionRelaySocket.open(address, room: room, by: Self.route(to: address.url(of: room), proxy))
    }

    func changes() -> AsyncStream<Void> { networkChanges() }

    static func route(to url: String, _ proxy: AgentProxy?) -> URLSessionRelaySocket.Route {
        guard let proxy, let parts = proxy.parts, let port = UInt16(parts.portInUse).flatMap(NWEndpoint.Port.init)
        else { return .ofTheSystem }
        guard proxy.takes(url) else { return .direct }
        var tunnel = ProxyConfiguration(
            httpCONNECTProxy: .hostPort(
                host: NWEndpoint.Host(parts.host.trimmingCharacters(in: ["[", "]"])),
                port: port
            ),
            tlsOptions: parts.scheme == "https" ? NWProtocolTLS.Options() : nil
        )
        tunnel.allowFailover = false
        if let credentials = proxy.credentials {
            tunnel.applyCredential(username: credentials.user, password: credentials.password)
        }
        return .through(tunnel)
    }
}
