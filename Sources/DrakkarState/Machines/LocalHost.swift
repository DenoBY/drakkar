import DrakkarModel
import DrakkarProtocol

/// This Mac's own host, whose engine runs in the app: the composition root builds it and gives it to
/// ``AppStore``, whose ``MachineStore`` alone connects to it; the stores reach it only through that
/// store's `HostClient`, the same way as a server's.
package struct LocalHost: Sendable {
    package var hostId: HostID
    /// The app's build, which the host in it runs too: the client asks for it exactly.
    package var build: String
    /// Opens a new connection to the host and gives the client's end.
    package var connect: @Sendable () async -> any HostTransport

    package init(
        hostId: HostID,
        build: String,
        connect: @escaping @Sendable () async -> any HostTransport
    ) {
        self.hostId = hostId
        self.build = build
        self.connect = connect
    }
}
