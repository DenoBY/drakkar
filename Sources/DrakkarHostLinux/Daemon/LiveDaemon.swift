import DrakkarModel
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

    /// What is on the daemon's socket.
    enum Probe: Sendable {
        /// Nobody listens there.
        case none
        /// A daemon that made the handshake.
        case daemon(LiveDaemon)
        /// A process of this user's that takes the connection and does not make the handshake: a daemon that
        /// hangs, or one whose answer this build cannot read.
        case silent(PeerCredentials)
    }

    /// Connects to the socket at `path` and makes the handshake.
    ///
    /// - Parameters:
    ///   - path: The daemon's socket.
    ///   - build: The build of this process, which the handshake gives as the client's.
    /// - Returns: The daemon, `nil` when none answers there.
    static func reach(_ path: String, build: String) async -> LiveDaemon? {
        guard case .daemon(let daemon) = await probe(path, build: build) else { return nil }
        return daemon
    }

    /// Connects to the socket at `path` and makes the handshake.
    ///
    /// - Parameters:
    ///   - path: The daemon's socket.
    ///   - build: The build of this process, which the handshake gives as the client's.
    /// - Returns: What is there.
    static func probe(_ path: String, build: String) async -> Probe {
        guard let (transport, peer) = try? await SocketTransport.connect(to: path) else { return .none }
        var configuration = HostClient.Configuration()
        configuration.handshakeTimeout = handshakeTimeout
        let client = HostClient(
            identity: HostClient.Identity(
                build: build,
                client: ClientInfo(
                    kind: ClientKind(rawValue: "drakkar-host"),
                    id: "drakkar-host",
                    name: "drakkar-host"
                ),
                // A daemon of another build is still met: it is the one to take over from.
                requiresExactBuild: false
            ),
            configuration: configuration
        )
        guard let handshake = try? await client.connect(over: transport) else {
            await client.disconnect()
            return .silent(peer)
        }
        return .daemon(LiveDaemon(client: client, handshake: handshake, peer: peer))
    }

    func keepsWork(from build: String, replace: Bool) -> Bool {
        if handshake.build == build { return !replace }
        return DrakkarBuild.newest(of: [handshake.build], newerThan: build) != nil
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
    ///
    /// - Returns: Whether it is gone.
    @discardableResult
    func ended(within limit: Duration) async -> Bool {
        await Self.ended(peer.pid, within: limit)
    }

    /// Waits until the process `pid` is gone, up to `limit`.
    ///
    /// - Returns: Whether it is gone.
    @discardableResult
    static func ended(_ pid: Int32, within limit: Duration) async -> Bool {
        await ProcessEnd.wait(for: pid, upTo: limit)
    }

    /// Hangs up.
    func disconnect() async {
        await client.disconnect()
    }
}
