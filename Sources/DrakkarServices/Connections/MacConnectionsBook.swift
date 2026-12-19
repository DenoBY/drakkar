import DrakkarCore
import DrakkarModel
import Foundation

/// The connections of the user's Mac for its engine: the two files, their values in Keychain, the gateway of the
/// panes' agents and the journal of calls of ``ConnectionServices``, the one set the window and the automations use.
package struct MacConnectionsBook: ConnectionsBook, ConnectionsBookEdits {
    private let services: ConnectionServices
    private let agentChanges: AgentChangeLog
    private static let log = DrakkarLog(.automations)

    /// Creates the book.
    ///
    /// - Parameters:
    ///   - services: The connections of the data folder `folder`.
    ///   - folder: Drakkar's data folder, where who saved what is noted.
    package init(services: ConnectionServices, folder: AppSupportFolder) {
        self.services = services
        agentChanges = AgentChangeLog(folder: folder)
    }

    private var config: ConnectionsConfig { services.config }

    // MARK: - ConnectionsBook

    package func snapshot() async throws(ConnectionsBookError) -> ConnectionsSnapshot {
        await config.snapshot()
    }

    package func secretsSet(of connections: [Connection]) async -> [String: [String: Bool]] {
        var set: [String: [String: Bool]] = [:]
        for connection in connections {
            for secret in connection.secretNames {
                do throws(ConnectionSecretError) {
                    set[connection.name, default: [:]][secret] = try await config.secrets.hasValue(
                        secret,
                        in: connection.name
                    )
                } catch {
                    // Keychain can't tell: the user sees it in Settings.
                    continue
                }
            }
        }
        return set
    }

    package var gateway: any ConnectionGateway { services.gateway }

    package func callRecords() -> [String: ConnectionCallRecord] {
        services.callJournal.records()
    }

    package var callJournal: URL? { services.callJournal.file }

    package func environment(for target: ConnectionTarget) async -> [String: String] {
        await Self.environment(for: target, in: config.snapshot(), secrets: config.secrets)
    }

    package var edits: (any ConnectionsBookEdits)? { self }

    /// The plain secrets the agents of `target` start with, by variable: those bound to its project, every one the
    /// agent lets in for Scratch (``ConnectionEnv/reachesScratch(_:)``); none of two that clash.
    ///
    /// A value Keychain can't give is left out, with a line in the log; the agent starts without it. Scratch reads
    /// without Keychain's dialogs: it takes every secret, and a dialog for each one this build may not read yet would
    /// stand between the user and Scratch.
    ///
    /// - Parameters:
    ///   - target: The project, by root, or Scratch.
    ///   - snapshot: The connections.
    ///   - secrets: Their values.
    /// - Returns: The values by variable.
    package static func environment(
        for target: ConnectionTarget,
        in snapshot: ConnectionsSnapshot,
        secrets: ConnectionSecrets
    ) async -> [String: String] {
        let pick = ConnectionEnv.pick(snapshot.envSecrets, for: target, by: ConnectionReach.key)
        var environment: [String: String] = [:]
        for (variable, name) in pick.connections {
            guard let connection = snapshot.entry(named: name)?.allowed else { continue }
            if target == .scratch {
                do throws(KeychainError) {
                    let secret = connection.shortName
                    let values = try await secrets.values(of: [secret], in: connection.name, asking: false)
                    if let value = values[secret] { environment[variable] = value }
                } catch {
                    log.error("A secret stays out of Scratch", detail: "\(name): \(error.description)")
                }
                continue
            }
            do throws(ConnectionRefusal) {
                if let value = try await secrets.select(for: connection).values[connection.shortName] {
                    environment[variable] = value
                }
            } catch {
                log.error("A secret stays out of an agent", detail: error.description)
            }
        }
        return environment
    }

    // MARK: - ConnectionsBookEdits

    package func propose(
        _ connection: Connection,
        by author: AgentChangeAuthor,
        asNew: Bool
    ) async throws(ConnectionsBookError) -> ConnectionEntry? {
        let before = await config.snapshot()
        try await Self.refusing { () async throws(ConnectionsConfigError) in
            try await config.propose(connection, asNew: asNew)
        }
        // The same settings again: whatever waits was not this agent's doing.
        if before.entry(named: connection.name)?.current != connection {
            let known = Set(before.entries.map(\.name)).union([connection.name])
            do throws(AutomationStoreError) {
                try await agentChanges.noteSave(of: connection, by: author, known: known)
            } catch {
                Self.log.error("Who saved a change was not noted", error: error)
            }
        }
        return await config.snapshot().entry(named: connection.name)
    }

    package func rename(_ name: String, to newName: String) async throws(ConnectionsBookError) -> [ConnectionRename] {
        try await relocating { () async throws(ConnectionsConfigError) in
            try await config.rename(name, to: newName)
            return [ConnectionRename(from: name, to: newName)]
        }
    }

    package func move(_ connection: String, toFolder folder: String?) async throws(ConnectionsBookError)
        -> [ConnectionRename]
    {
        try await relocating { () async throws(ConnectionsConfigError) in
            try await config.file(connection, in: folder)
        }
    }

    package func addFolder(_ name: String, moving connection: String) async throws(ConnectionsBookError)
        -> [ConnectionRename]
    {
        try await relocating { () async throws(ConnectionsConfigError) in
            try await config.addFolder(name, moving: connection)
        }
    }

    package func bind(connection: String, to binding: ConnectionBinding) async throws(ConnectionsBookError) {
        try await Self.refusing { () async throws(ConnectionsConfigError) in
            try await config.bind(connection: connection, to: binding)
        }
    }

    package func remove(_ name: String) async throws(ConnectionsBookError) {
        try await Self.refusing { () async throws(ConnectionsConfigError) in
            guard await config.snapshot().entry(named: name) != nil else { throw .noSuchConnection(name) }
            try await config.remove(name)
        }
        await services.callJournal.forget(name)
    }

    /// Runs a change that gives connections new names, then keeps by the new names who saved what waits for Allow and
    /// how the last calls went.
    private func relocating(
        _ change: () async throws(ConnectionsConfigError) -> [ConnectionRename]
    ) async throws(ConnectionsBookError) -> [ConnectionRename] {
        let before = await config.snapshot()
        let renames = try await Self.refusing(change)
        for rename in renames {
            guard let waiting = before.entry(named: rename.from).flatMap({ $0.change == nil ? nil : $0.current })
            else { continue }
            do throws(AutomationStoreError) {
                try await agentChanges.noteRename(of: waiting, to: rename.to)
            } catch {
                Self.log.error("A renamed change lost who saved it", error: error)
            }
        }
        await services.callJournal.rename(renames.map { (from: $0.from, to: $0.to) })
        return renames
    }

    private static func refusing<Value>(
        _ change: () async throws(ConnectionsConfigError) -> Value
    ) async throws(ConnectionsBookError) -> Value {
        do throws(ConnectionsConfigError) {
            return try await change()
        } catch {
            throw ConnectionsBookError(ErrorText.of(error))
        }
    }
}
