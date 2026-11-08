import DrakkarModel
import DrakkarProtocol

/// This Mac's own host, whose engine runs in the app: the composition root builds it, and the stores reach
/// it only through ``MachineStore`` and its `HostClient`, the same way as a server's.
package struct LocalHost: Sendable {
    package var hostId: HostID
    /// The app's build, which the host in it runs too: the client asks for it exactly.
    package var build: String
    /// The Mac's name, which the client gives in the handshake.
    package var name: String
    /// Opens a new connection to the host and gives the client's end.
    package var connect: @Sendable () async -> any HostTransport

    package init(
        hostId: HostID,
        build: String,
        name: String,
        connect: @escaping @Sendable () async -> any HostTransport
    ) {
        self.hostId = hostId
        self.build = build
        self.name = name
        self.connect = connect
    }
}
