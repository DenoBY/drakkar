import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The connections of a server: the copy of the Mac's it keeps (``ConnectionStore``), which only the Mac's sync
/// changes, called through the server's gateway, each call noted in the machine's journal.
package struct ServerConnectionsBook: ConnectionsBook {
    /// The copy, which `connection.*` serves to the Mac's sync.
    package let store: ConnectionStore
    package let gateway: any ConnectionGateway
    private let journal: ConnectionCallJournal?
    private let log: DrakkarLog

    /// Why the agents' connections are not there when the copy does not read.
    private static let unreadable = ConnectionsBookError("Drakkar could not read this server's connections.")

    /// Creates the book.
    ///
    /// - Parameters:
    ///   - store: The copy of the Mac's connections.
    ///   - machineFolder: The machine's own state folder, where the calls are kept; `nil` keeps them nowhere.
    ///   - processes: Runs the servers, `curl` and `ssh` of the calls.
    ///   - log: Where a copy that does not read and a failed call are told.
    package init(store: ConnectionStore, machineFolder: URL?, processes: any ProcessRunner, log: DrakkarLog) {
        self.store = store
        self.log = log
        let journal = machineFolder.map { ConnectionCallJournal(inMachineFolder: $0, log: log.in(.automations)) }
        self.journal = journal
        gateway = MachineConnectionGateway.server(
            connections: ServerAutomationConnections(store: store, program: "", log: log),
            processes: processes,
            environment: ProcessInfo.processInfo.environment,
            folder: FileManager.default.temporaryDirectory,
            home: SSHKeyPath.home,
            journal: journal,
            log: log.in(.automations)
        )
    }

    package func snapshot() async throws(ConnectionsBookError) -> ConnectionsSnapshot {
        do throws(HostError) {
            return ConnectionsSnapshot(synced: try await store.list())
        } catch {
            log.error("The server's connections do not read", error: error)
            throw Self.unreadable
        }
    }

    package func secretsSet(of secrets: [String: [String]]) async -> [String: [String: Bool]] {
        guard let kept = try? await store.secrets() else { return [:] }
        let keys = Set(kept.map(\.key))
        var set: [String: [String: Bool]] = [:]
        for (connection, names) in secrets {
            for secret in names {
                set[connection, default: [:]][secret] = keys.contains(SecretKey(connection: connection, name: secret))
            }
        }
        return set
    }

    package func callRecords() -> [String: ConnectionCallRecord] {
        journal?.records() ?? [:]
    }

    package var callJournal: URL? {
        journal?.file
    }

    package func environment(for target: ConnectionTarget) async -> [String: String] {
        await ServerAutomationConnections(store: store, program: "", log: log).agentEnvironment(for: target)
    }

    package var connectionsFile: URL? { nil }

    package var edits: (any ConnectionsBookEdits)? { nil }
}
