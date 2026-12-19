#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The processes on the client ends of a machine's loopback TCP connections.
package protocol LoopbackPeers: Sendable {
    /// Returns whether a process of the process session `session` holds the client end of the loopback TCP
    /// connection from `peerPort` to `port`.
    func session(_ session: Int32, holdsConnectionFrom peerPort: UInt16, to port: UInt16) -> Bool
}

/// A machine whose connections are not known: no caller is ever proven.
package struct UnknownLoopbackPeers: LoopbackPeers {
    package init() {}

    package func session(_ session: Int32, holdsConnectionFrom peerPort: UInt16, to port: UInt16) -> Bool {
        false
    }
}

/// Decides whether the caller of `/env` runs in the pane it names.
///
/// The token and the pane ids are in the environment of every agent, which any process of the user reads
/// (`ps -E`); only the process on the other end of the socket tells the panes apart. A pane's processes share the
/// process session of its terminal, which no process outside the pane can join.
package struct HookCallerCheck: Sendable {
    private let peers: any LoopbackPeers
    private let ownSession: Int32

    /// Creates a check.
    ///
    /// - Parameters:
    ///   - peers: The connections of this machine.
    ///   - ownSession: The process session of the hook server's own process, which is no pane's.
    package init(peers: any LoopbackPeers, ownSession: Int32 = getsid(0)) {
        self.peers = peers
        self.ownSession = ownSession
    }

    /// Returns whether a process of the pane's terminal session `paneSession` sent the request that came from
    /// `peerPort` to the server's `port`; false when a port is not known.
    package func admits(paneSession: Int32, peerPort: UInt16?, port: UInt16?) -> Bool {
        guard paneSession > 1, paneSession != ownSession, let peerPort, let port else { return false }
        return peers.session(paneSession, holdsConnectionFrom: peerPort, to: port)
    }
}
