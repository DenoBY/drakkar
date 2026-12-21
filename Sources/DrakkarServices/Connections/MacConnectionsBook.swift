import DrakkarCore
import DrakkarModel
import Foundation

/// The connections of the user's Mac for its engine: the two files, their values in Keychain, the gateway of the
/// panes' agents and the journal of calls of ``ConnectionServices``, the one set the window and the automations use.
package struct MacConnectionsBook: ConnectionsBook, ConnectionsBookEdits {
    private let services: ConnectionServices
    private let agentChanges: AgentChangeLog
    private let removesLeftValues: Bool
    package let connectionsFile: URL?
    package let revocationsOfDeleted = TaskBag()
    private static let log = DrakkarLog(.automations)

    /// Creates the book.
    ///
    /// - Parameters:
    ///   - services: The connections of the data folder `folder`.
    ///   - folder: Drakkar's data folder, where who saved what is noted.
    ///   - removesLeftValues: Whether ``removeLeftValues()`` erases what no connection names: only on the standard data
    ///     folder, as another one, a test's or a harness's, shares the service in Keychain with the user's connections
    ///     and names none of them.
    package init(services: ConnectionServices, folder: AppSupportFolder, removesLeftValues: Bool) {
        self.services = services
        agentChanges = AgentChangeLog(folder: folder)
        self.removesLeftValues = removesLeftValues
        connectionsFile = folder.file(ConnectionsConfig.fileName)
    }

    private var config: ConnectionsConfig { services.config }

    // MARK: - ConnectionsBook

    package func snapshot() async throws(ConnectionsBookError) -> ConnectionsSnapshot {
        await config.snapshot()
    }

    package func secretsSet(of secrets: [String: [String]]) async -> [String: [String: Bool]] {
        var set: [String: [String: Bool]] = [:]
        for (connection, names) in secrets {
            for secret in names {
                do throws(ConnectionSecretError) {
                    set[connection, default: [:]][secret] = try await config.secrets.hasValue(secret, in: connection)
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
                    log.error("A secret stays out of Scratch", error: error, context: name)
                }
                continue
            }
            do throws(ConnectionRefusal) {
                if let value = try await secrets.select(for: connection).values[connection.shortName] {
                    environment[variable] = value
                }
            } catch {
                log.error("A secret stays out of an agent", error: error)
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

    package func rename(_ name: String, to newName: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        try await relocating { () async throws(ConnectionsConfigError) in
            try await Self.freeing([newName], freeing)
            try await config.rename(name, to: newName)
            return [ConnectionRename(from: name, to: newName)]
        }
    }

    package func move(_ connection: String, toFolder folder: String?, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        try await relocating { () async throws(ConnectionsConfigError) in
            try await config.file(connection, in: folder, freeing: Self.bridged(freeing))
        }
    }

    package func addFolder(_ name: String, moving connection: String?, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        try await relocating { () async throws(ConnectionsConfigError) in
            try await config.addFolder(name, moving: connection, freeing: Self.bridged(freeing))
        }
    }

    package func renameFolder(_ name: String, to newName: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        try await relocating { () async throws(ConnectionsConfigError) in
            try await config.renameFolder(name, to: newName, freeing: Self.bridged(freeing))
        }
    }

    package func removeFolder(_ name: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        try await relocating { () async throws(ConnectionsConfigError) in
            try await config.removeFolder(name, freeing: Self.bridged(freeing))
        }
    }

    package func move(
        _ item: ConnectionListItem,
        to place: ConnectionListPlace,
        freeing: @escaping ConnectionNamesFreeing
    ) async throws(ConnectionsBookError) -> [ConnectionRename] {
        try await relocating { () async throws(ConnectionsConfigError) in
            try await config.move(item, to: place, freeing: Self.bridged(freeing))
        }
    }

    package func bind(connection: String, to binding: ConnectionBinding) async throws(ConnectionsBookError) {
        try await Self.refusing { () async throws(ConnectionsConfigError) in
            try await config.bind(connection: connection, to: binding)
        }
    }

    package func bind(folder: String, to binding: ConnectionBinding) async throws(ConnectionsBookError) {
        try await Self.refusing { () async throws(ConnectionsConfigError) in
            try await config.bind(folder: folder, to: binding)
        }
    }

    package func save(_ connection: Connection, replacing shown: Connection?) async throws(ConnectionsBookError)
        -> ConnectionSaveResult
    {
        try await Self.refusing { () async throws(ConnectionsConfigError) in
            try await config.saveFromForm(connection, replacing: shown)
        }
    }

    package func allow(_ name: String, shown: Connection?) async throws(ConnectionsBookError) {
        try await Self.refusing { () async throws(ConnectionsConfigError) in
            try await config.allow(name, shown: shown)
        }
    }

    package func add(_ imported: ImportedConnection) async throws(ConnectionsBookError) {
        try await Self.refusing { () async throws(ConnectionsConfigError) in
            try await config.add(imported)
        }
    }

    package func authors(of waiting: [Connection]) async -> [String: AgentChangeAuthor] {
        waiting.isEmpty ? [:] : agentChanges.authors(ofConnections: waiting)
    }

    package func setValues(_ values: [String: SecretValue], in connection: String) async throws(ConnectionsBookError) {
        do throws(ConnectionSecretError) {
            for (secret, value) in values.sorted(by: { $0.key < $1.key }) {
                try await config.secrets.set(value.revealed, for: secret, in: connection)
            }
        } catch {
            throw ConnectionsBookError(ErrorText.of(error))
        }
    }

    package func values(of secrets: [String], in connection: String) async throws(ConnectionsBookError)
        -> SecretValuesBefore
    {
        do throws(KeychainError) {
            let values = try await config.secrets.values(of: secrets, in: connection, asking: true)
            return SecretValuesBefore(connection: connection, secrets: secrets, values: SecretValue.wrapping(values))
        } catch {
            throw ConnectionsBookError(ErrorText.of(error))
        }
    }

    package func putBack(_ before: SecretValuesBefore) async {
        do throws(ConnectionSecretError) {
            for secret in before.secrets {
                if let value = before.values[secret] {
                    try await config.secrets.set(value.revealed, for: secret, in: before.connection)
                } else {
                    try await config.secrets.remove(secret, in: before.connection)
                }
            }
        } catch {
            Self.log.error("A key the user gave up on stayed", error: error)
        }
    }

    package func noteCalls(_ calls: [String: ConnectionCallRecord], madeOn machine: String?) async
        -> [String: ConnectionCallRecord]
    {
        let journal = services.callJournal
        var kept: [String: ConnectionCallRecord] = [:]
        for (name, call) in calls.sorted(by: { $0.key < $1.key }) {
            guard let machine else {
                await journal.note(name, failure: call.failure, caller: call.caller, at: call.at)
                kept[name] = journal.records()[name]
                continue
            }
            let caller = "\(call.caller ?? "a call") on \(machine)"
            kept[name] = await journal.merge(name, failure: call.failure, caller: caller, at: call.at)
        }
        return kept
    }

    package func remove(_ name: String) async throws(ConnectionsBookError) -> RemovedConnection {
        let removed = try await Self.refusing { () async throws(ConnectionsConfigError) -> RemovedConnection in
            let snapshot = await config.snapshot()
            guard let entry = snapshot.entry(named: name) else { throw .noSuchConnection(name) }
            let removed = RemovedConnection(
                entry: entry,
                place: snapshot.layout.place(of: .connection(name)),
                binding: snapshot.bindings.own(name)
            )
            try await config.remove(name)
            return removed
        }
        await services.callJournal.forget(name)
        return removed
    }

    package func restore(_ removed: RemovedConnection) async throws(ConnectionsBookError) {
        try await Self.refusing { () async throws(ConnectionsConfigError) in
            try await config.restore(removed.entry, binding: removed.binding, at: removed.place)
        }
    }

    package func eraseValues(of name: String) async throws(ConnectionsBookError) {
        // The grant would outlive the tokens erased below; a sign-out that fails must not keep the values.
        try? await config.signIns.records.signOutDeleted([name], revoking: revocationsOfDeleted)
        do throws(ConnectionSecretError) {
            try await config.secrets.removeAll(of: name)
        } catch {
            throw ConnectionsBookError(ErrorText.of(error))
        }
    }

    package func recoverMoves() async {
        await config.recoverMovesOnce()
    }

    package func removeLeftValues() async {
        // Values on their way to new names are left values until the moves are recovered.
        await config.recoverMovesOnce()
        guard removesLeftValues else { return }
        do throws(ConnectionsConfigError) {
            _ = try await config.removeLeftValuesOnce()
        } catch {
            Self.log.error("Values of deleted connections stayed", error: error)
        }
    }

    /// The engine's clearing of names, as the files' changes call it.
    private static func bridged(_ freeing: @escaping ConnectionNamesFreeing) -> ConnectionsConfig.NameFreeing {
        { names throws(ConnectionsConfigError) in try await Self.freeing(names, freeing) }
    }

    private static func freeing(_ names: [String], _ freeing: ConnectionNamesFreeing)
        async throws(ConnectionsConfigError)
    {
        do throws(ConnectionsBookError) {
            try await freeing(names)
        } catch {
            throw .notFreed(ErrorText.of(error))
        }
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
