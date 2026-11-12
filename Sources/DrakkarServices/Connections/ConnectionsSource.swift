import DrakkarCore
import DrakkarModel
import Foundation

/// The connections this Mac allowed, as the machines that sync connections get them.
package struct AllowedConnections: Sendable, Hashable {
    /// Each allowed connection; its `project` is the root on this Mac of the project its folder is bound to.
    ///
    /// An SSH connection carries the path of the key on each machine, which the sync gives each machine its own of
    /// alone.
    package var connections: [SyncedConnection]
    /// The values of their secrets, by key; an SSH key and its passphrase are never among them.
    package var secrets: [SecretKey: String]

    package init(connections: [SyncedConnection] = [], secrets: [SecretKey: String] = [:]) {
        self.connections = connections
        self.secrets = secrets
    }
}

/// Why the connections for the machines could not be read.
package enum ConnectionsSourceError: Error, Sendable, Hashable, CustomStringConvertible {
    /// The copy of what the user allowed does not read: nothing goes, so the machines keep what they have.
    case unreadable(PersistenceError)
    case keychain(KeychainError)
    /// Connections are being renamed with their values: the rename's end reads them again.
    case renaming

    package var description: String {
        switch self {
        case .unreadable: "\(ConnectionsConfig.allowedFileName) can't be read"
        case .keychain(let error): "Keychain: \(error)"
        case .renaming: "connections are being renamed"
        }
    }
}

/// Reads what the machines that sync connections get: only what the user allowed, with its values.
package protocol ConnectionsSourceReading: Sendable {
    /// The allowed connections and their values.
    ///
    /// - Parameter asking: Whether Keychain may ask the user; a sync that runs by itself never does.
    /// - Returns: The connections and their values.
    /// - Throws: `ConnectionsSourceError`.
    func read(asking: Bool) async throws(ConnectionsSourceError) -> AllowedConnections
}

/// The allowed connections of this Mac's files, their values from Keychain.
package struct KeychainConnectionsSource: ConnectionsSourceReading {
    private let config: ConnectionsConfig

    package init(config: ConnectionsConfig) {
        self.config = config
    }

    package func read(asking: Bool) async throws(ConnectionsSourceError) -> AllowedConnections {
        try await config.syncSource(asking: asking)
    }
}

extension ConnectionsConfig {
    /// The secrets that never leave this Mac: an SSH key works only with this Mac's `known_hosts`, and its passphrase
    /// goes to `ssh` alone.
    nonisolated static let unsyncedSecrets: Set<String> = [
        ConnectionSecrets.sshKeyName, ConnectionSecrets.sshPassphraseName,
    ]

    /// Builds what the machines get from the allowed copy alone: a connection waiting for Allow goes as last allowed.
    ///
    /// A folder the two files bind to different projects is nobody's on this Mac, so its connections stay here.
    ///
    /// - Parameters:
    ///   - allowed: The allowed copy's connections.
    ///   - allowedProjects: The projects the copy binds folders to, by folder.
    ///   - liveFolders: The folders of `connections.json`, with the projects it binds them to.
    ///   - knownHosts: The lines of `known_hosts` the user confirmed for an SSH connection's host.
    ///   - values: Reads the values Keychain holds of the secrets named of a connection.
    /// - Returns: The connections and their values.
    /// - Throws: `ConnectionsSourceError.keychain`.
    nonisolated static func source(
        allowed: [Connection],
        allowedProjects: [String: String],
        liveFolders: [ConnectionFolder],
        knownHosts: (SSHServer) -> [String] = { _ in [] },
        values: (Connection, [String]) async throws(KeychainError) -> [String: String]
    ) async throws(ConnectionsSourceError) -> AllowedConnections {
        var source = AllowedConnections()
        for connection in allowed {
            var project: String?
            if let folder = ConnectionName.folder(of: connection.name) {
                let bindings = [allowedProjects[folder], liveFolders.first { $0.name == folder }?.project]
                let bound = Set(bindings.compactMap { $0.flatMap(ConnectionReach.key) })
                guard bound.count <= 1 else { continue }
                project = bound.first
            }
            guard var synced = try? connection.synced(project: project) else { continue }
            if case .ssh(let server) = connection.kind { synced.knownHosts = knownHosts(server) }
            let names = connection.secretNames.filter { !Self.unsyncedSecrets.contains($0) }
            let found: [String: String]
            do throws(KeychainError) {
                found = try await values(connection, names)
            } catch {
                throw .keychain(error)
            }
            source.connections.append(synced)
            for (name, value) in found {
                source.secrets[SecretKey(connection: connection.name, name: name)] = value
            }
        }
        return source
    }
}
