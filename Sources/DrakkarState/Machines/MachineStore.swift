import DrakkarModel
import DrakkarProtocol
import Observation
import os

/// A machine Drakkar works on, and the client of its host.
package struct Machine: Identifiable, Sendable {
    package let id: HostID
    /// The client of the machine's host: the only way to the machine's data.
    package let client: HostClient
    package internal(set) var status: MachineStatus
}

/// Where the app is with a machine's host.
package enum MachineStatus: Sendable, Hashable {
    case connecting
    /// Connected, and every call goes through.
    case online
    /// Connected to a host of another build or protocol version: only `host.*` calls go through.
    case incompatible
    case offline

    init(_ state: HostClient.State) {
        switch state {
        case .disconnected: self = .offline
        case .connecting: self = .connecting
        case .connected(_, .compatible): self = .online
        case .connected(_, .hostUpdateNeeded), .connected(_, .protocolMismatch): self = .incompatible
        }
    }
}

/// The machines and the clients of their hosts: this Mac, whose host runs in the app.
@MainActor
@Observable
package final class MachineStore {
    /// This Mac: its host's engine runs in the app, behind the same client as a server's.
    package private(set) var thisMac: Machine
    @ObservationIgnored private let connectToThisMac: @Sendable () async -> any HostTransport
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")

    package init(thisMac host: LocalHost) {
        // This Mac's client goes by its machine's id.
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.build,
                client: ClientInfo(kind: .mac, id: host.hostId.rawValue, name: host.name),
                requiresExactBuild: true
            )
        )
        thisMac = Machine(id: host.hostId, client: client, status: .offline)
        connectToThisMac = host.connect
    }

    /// Connects to this Mac's host; ``thisMac`` follows the connection in its status.
    func start() {
        let client = thisMac.client
        tasks.append(
            Task { [weak self] in
                for await state in client.stateChanges {
                    self?.thisMac.status = MachineStatus(state)
                }
            }
        )
        tasks.append(
            Task { [connectToThisMac] in
                let transport = await connectToThisMac()
                do throws(HostError) {
                    try await client.connect(over: transport)
                } catch {
                    Self.log.error("This Mac's host refused the connection: \(error.kind, privacy: .public)")
                }
            }
        )
    }

    /// Closes the connections, before the app quits.
    func stop() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        await thisMac.client.disconnect()
        thisMac.status = MachineStatus(await thisMac.client.state)
    }
}
