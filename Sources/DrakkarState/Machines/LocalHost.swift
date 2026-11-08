import DrakkarModel
import DrakkarProtocol

/// This Mac's own host, whose engine runs in the app: the composition root builds it and gives it to
/// ``AppStore``, whose ``MachineStore`` alone connects to it; the stores reach it only through its
/// `HostClient`, the same way as a server's.
package struct LocalHost: Sendable {
    package let hostId: HostID
    /// The app's build, which the host in it runs too: the client asks for it exactly.
    package let build: String
    /// Opens a new connection to the host and gives the client's end.
    package let connect: @Sendable () async -> any HostTransport
    /// The client of the host, which ``MachineStore`` keeps connected: the composition root hands it to
    /// the services that reach this Mac, such as its git.
    package let client: HostClient

    package init(
        hostId: HostID,
        build: String,
        connect: @escaping @Sendable () async -> any HostTransport
    ) {
        self.hostId = hostId
        self.build = build
        self.connect = connect
        var configuration = HostClient.Configuration()
        // In memory nothing can drop silently: a heartbeat would only wake the Mac for nothing.
        configuration.connection = .inMemory
        // This Mac's client goes by its machine's id.
        client = HostClient(
            identity: HostClient.Identity(
                build: build,
                client: ClientInfo(kind: .mac, id: hostId.rawValue, name: "This Mac"),
                requiresExactBuild: true
            ),
            configuration: configuration,
            // ``MachineStore`` connects it as the app starts: a call made before waits rather than fails.
            waitsForFirstConnection: true
        )
    }
}
