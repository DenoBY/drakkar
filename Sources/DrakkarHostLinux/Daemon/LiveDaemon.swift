import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The daemon that answers on the daemon's socket, met with a handshake: the only sign of a live daemon, since a
/// pid file outlives a daemon that died or hangs.
struct LiveDaemon: Sendable {
    let client: HostClient
    let handshake: InitializeResult
    /// The daemon's process, as the kernel says of the connection.
    let peer: PeerCredentials

    /// How long a handshake may take; a daemon that has not answered by then counts as none.
    static let handshakeTimeout: Duration = .seconds(5)

    /// Connects to the socket at `path` and makes the handshake.
    ///
    /// - Parameter build: The build of this process, which the handshake gives as the client's.
    /// - Returns: The daemon, `nil` when none answers there.
    static func reach(_ path: String, build: String) async -> LiveDaemon? {
        guard let (transport, peer) = try? await SocketTransport.connect(to: path) else { return nil }
        var configuration = HostClient.Configuration()
        configuration.handshakeTimeout = handshakeTimeout
        let client = HostClient(
            identity: HostClient.Identity(
                build: build,
                client: ClientInfo(kind: ClientKind(rawValue: "drakkar-host"), id: "drakkar-host", name: "drakkar-host"),
                // A daemon of another build is still met: it is the one to take over from.
                requiresExactBuild: false
            ),
            configuration: configuration
        )
        guard let handshake = try? await client.connect(over: transport) else {
            await client.disconnect()
            return nil
        }
        return LiveDaemon(client: client, handshake: handshake, peer: peer)
    }

    /// Asks the daemon to give way to this process's, and hangs up once it agrees, which lets it end.
    ///
    /// - Throws: `HostError`: the daemon refused, or did not answer within the handshake's timeout.
    func handOver(to build: String) async throws(HostError) {
        let client = client
        let timer = Task {
            try await Task.sleep(for: Self.handshakeTimeout)
            await client.abandonPending()
        }
        defer { timer.cancel() }
        do throws(HostError) {
            _ = try await client.call(.handover, HandoverParams(build: build))
        } catch {
            await client.disconnect()
            throw error
        }
        await client.disconnect()
    }

    /// Waits until the daemon's process is gone, up to `limit`.
    func ended(within limit: Duration) async {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while clock.now < deadline, POSIX.isRunning(peer.pid) {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Hangs up.
    func disconnect() async {
        await client.disconnect()
    }
}
