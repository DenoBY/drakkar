import DrakkarModel
import Foundation
import Synchronization

/// A machine's connections in memory, for the tests of what the engine does with them: with ``edits`` the user's
/// Mac's own, without a copy of the Mac's that only the Mac's sync changes.
package final class MemoryConnectionsBook: ConnectionsBook, ConnectionsBookEdits {
    /// What the book holds.
    package struct State: Sendable {
        package var snapshot: ConnectionsSnapshot
        /// The secrets with a value.
        package var values: Set<SecretKey>
        /// What agents proposed, in order.
        package var proposed: [AgentChangeAuthor] = []
        /// The connections deleted, in order.
        package var removed: [String] = []
        /// The names whose values were erased, in order.
        package var erased: [String] = []
        /// How many times the values no connection names were erased: once a launch.
        package var leftRemovals = 0
        /// The last call of each connection.
        package var calls: [String: ConnectionCallRecord] = [:]
    }

    package let state: Mutex<State>
    package let gateway: any ConnectionGateway
    /// Runs once, the next time values no connection names are removed, as a test's change in the middle of a call.
    package let beforeLeftValues = Mutex<(@Sendable () async -> Void)?>(nil)
    private let changes: Bool

    /// Creates the book.
    ///
    /// - Parameters:
    ///   - allowed: The connections, each allowed as it is.
    ///   - bindings: Who the user bound them and their folders to.
    ///   - values: The secrets with a value.
    ///   - gateway: Calls them.
    ///   - changes: Whether agents change them, as on the user's Mac.
    package init(
        _ allowed: [Connection] = [],
        bindings: ConnectionBindings = ConnectionBindings(),
        values: Set<SecretKey> = [],
        gateway: any ConnectionGateway = NoConnectionGateway(),
        changes: Bool = true
    ) {
        let entries = allowed.map { ConnectionEntry(name: $0.name, current: $0, allowed: $0) }
        state = Mutex(
            State(
                snapshot: ConnectionsSnapshot(
                    entries: entries,
                    folders: ConnectionFolder.derived([], connections: allowed),
                    bindings: bindings
                ),
                values: values
            )
        )
        self.gateway = gateway
        self.changes = changes
    }

    package var snapshotNow: ConnectionsSnapshot {
        state.withLock { $0.snapshot }
    }

    // MARK: - ConnectionsBook

    package func snapshot() async throws(ConnectionsBookError) -> ConnectionsSnapshot {
        snapshotNow
    }

    package func secretsSet(of secrets: [String: [String]]) async -> [String: [String: Bool]] {
        let values = state.withLock { $0.values }
        var set: [String: [String: Bool]] = [:]
        for (connection, names) in secrets {
            for secret in names {
                set[connection, default: [:]][secret] = values.contains(SecretKey(connection: connection, name: secret))
            }
        }
        return set
    }

    package func callRecords() -> [String: ConnectionCallRecord] { state.withLock { $0.calls } }

    package var callJournal: URL? { nil }

    package var connectionsFile: URL? { nil }

    package func environment(for target: ConnectionTarget) async -> [String: String] { [:] }

    package var edits: (any ConnectionsBookEdits)? { changes ? self : nil }

    // MARK: - ConnectionsBookEdits

    package func propose(
        _ connection: Connection,
        by author: AgentChangeAuthor,
        asNew: Bool
    ) async throws(ConnectionsBookError) -> ConnectionEntry? {
        try state.withLock { state throws(ConnectionsBookError) -> ConnectionEntry? in
            let index = state.snapshot.entries.firstIndex { $0.name == connection.name }
            if asNew, index != nil { throw ConnectionsBookError("\(connection.name) was added meanwhile.") }
            if let index {
                state.snapshot.entries[index].current = connection
            } else {
                state.snapshot.entries.append(ConnectionEntry(name: connection.name, current: connection, allowed: nil))
            }
            state.proposed.append(author)
            Self.refile(&state.snapshot)
            return state.snapshot.entry(named: connection.name)
        }
    }

    package func rename(_ name: String, to newName: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        try await freeing([newName])
        return try state.withLock { state throws(ConnectionsBookError) -> [ConnectionRename] in
            try Self.rename(name, to: newName, in: &state)
        }
    }

    package func move(_ connection: String, toFolder folder: String?, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        let newName = ConnectionName.full(ConnectionName.short(of: connection), in: folder)
        try await freeing([newName])
        return try state.withLock { state throws(ConnectionsBookError) -> [ConnectionRename] in
            try Self.rename(connection, to: newName, in: &state)
        }
    }

    package func addFolder(_ name: String, moving connection: String?, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        let newName = connection.map { ConnectionName.full(ConnectionName.short(of: $0), in: name) }
        if let newName { try await freeing([newName]) }
        return try state.withLock { state throws(ConnectionsBookError) -> [ConnectionRename] in
            state.snapshot.folders.append(ConnectionFolder(name: name))
            guard let connection, let newName else { return [] }
            return try Self.rename(connection, to: newName, in: &state)
        }
    }

    package func renameFolder(_ name: String, to newName: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        try await refile(folder: name, to: newName, freeing: freeing)
    }

    package func removeFolder(_ name: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        try await refile(folder: name, to: nil, freeing: freeing)
    }

    package func move(
        _ item: ConnectionListItem,
        to place: ConnectionListPlace,
        freeing: @escaping ConnectionNamesFreeing
    ) async throws(ConnectionsBookError) -> [ConnectionRename] {
        guard case .connection(let name) = item, ConnectionName.folder(of: name) != place.folder else { return [] }
        return try await move(name, toFolder: place.folder, freeing: freeing)
    }

    package func bind(folder: String, to binding: ConnectionBinding) async throws(ConnectionsBookError) {
        state.withLock { $0.snapshot.bindings = $0.snapshot.bindings.binding(folder: folder, to: binding) }
    }

    package func save(_ connection: Connection, replacing shown: Connection?) async throws(ConnectionsBookError)
        -> ConnectionSaveResult
    {
        try state.withLock { state throws(ConnectionsBookError) -> ConnectionSaveResult in
            let index = state.snapshot.entries.firstIndex { $0.name == connection.name }
            if shown == nil, index != nil { throw ConnectionsBookError.nameTaken(connection.name) }
            let entry = ConnectionEntry(name: connection.name, current: connection, allowed: connection)
            if let index { state.snapshot.entries[index] = entry } else { state.snapshot.entries.append(entry) }
            Self.refile(&state.snapshot)
            return .allowed
        }
    }

    package func allow(_ name: String, shown: Connection?) async throws(ConnectionsBookError) {
        try state.withLock { state throws(ConnectionsBookError) in
            guard let index = state.snapshot.entries.firstIndex(where: { $0.name == name }),
                state.snapshot.entries[index].current == shown
            else { throw ConnectionsBookError("\(name) changed since it was shown.") }
            state.snapshot.entries[index].allowed = shown
            if shown == nil { state.snapshot.entries.remove(at: index) }
            Self.refile(&state.snapshot)
        }
    }

    package func add(_ imported: ImportedConnection) async throws(ConnectionsBookError) {
        _ = try await save(imported.connection, replacing: nil)
        let name = imported.connection.name
        state.withLock { state in
            for secret in imported.secrets.values.keys {
                state.values.insert(SecretKey(connection: name, name: secret))
            }
        }
    }

    package func authors(of waiting: [Connection]) async -> [String: AgentChangeAuthor] { [:] }

    package func setValues(_ values: [String: SecretValue], in connection: String) async throws(ConnectionsBookError) {
        state.withLock { state in
            for secret in values.keys { state.values.insert(SecretKey(connection: connection, name: secret)) }
        }
    }

    package func values(of secrets: [String], in connection: String) async throws(ConnectionsBookError)
        -> SecretValuesBefore
    {
        let set = state.withLock { $0.values }
        let had = secrets.filter { set.contains(SecretKey(connection: connection, name: $0)) }
        return SecretValuesBefore(
            connection: connection,
            secrets: secrets,
            values: Dictionary(uniqueKeysWithValues: had.map { ($0, SecretValue("set")) })
        )
    }

    package func putBack(_ before: SecretValuesBefore) async {
        state.withLock { state in
            for secret in before.secrets {
                let key = SecretKey(connection: before.connection, name: secret)
                if before.values[secret] == nil { state.values.remove(key) } else { state.values.insert(key) }
            }
        }
    }

    package func noteCalls(_ calls: [String: ConnectionCallRecord], madeOn machine: String?) async
        -> [String: ConnectionCallRecord]
    {
        state.withLock { $0.calls.merge(calls) { _, new in new } }
        return calls
    }

    /// Gives the connections of the folder `name` the folder `newName`, `nil` for none.
    private func refile(folder name: String, to newName: String?, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]
    {
        let members = state.withLock { $0.snapshot.folders.first { $0.name == name }?.connections ?? [] }
        let moves = members.map { ($0, ConnectionName.full(ConnectionName.short(of: $0), in: newName)) }
        try await freeing(moves.map(\.1))
        return try state.withLock { state throws(ConnectionsBookError) -> [ConnectionRename] in
            var renames: [ConnectionRename] = []
            for (from, to) in moves { renames += try Self.rename(from, to: to, in: &state) }
            state.snapshot.folders.removeAll { $0.name == name }
            if let newName { state.snapshot.folders.append(ConnectionFolder(name: newName)) }
            Self.refile(&state.snapshot)
            return renames
        }
    }

    package func bind(connection: String, to binding: ConnectionBinding) async throws(ConnectionsBookError) {
        state.withLock { $0.snapshot.bindings = $0.snapshot.bindings.binding(connection: connection, to: binding) }
    }

    package func remove(_ name: String) async throws(ConnectionsBookError) -> RemovedConnection {
        try state.withLock { state throws(ConnectionsBookError) -> RemovedConnection in
            guard let entry = state.snapshot.entry(named: name) else {
                throw ConnectionsBookError("\(name) is not there.")
            }
            let removed = RemovedConnection(
                entry: entry,
                place: state.snapshot.layout.place(of: .connection(name)),
                binding: state.snapshot.bindings.own(name)
            )
            state.snapshot.entries.removeAll { $0.name == name }
            state.snapshot.bindings = state.snapshot.bindings.removing(connection: name)
            state.removed.append(name)
            Self.refile(&state.snapshot)
            return removed
        }
    }

    package func restore(_ removed: RemovedConnection) async throws(ConnectionsBookError) {
        try state.withLock { state throws(ConnectionsBookError) in
            let name = removed.entry.name
            guard state.snapshot.entry(named: name) == nil else { throw ConnectionsBookError("\(name) is taken.") }
            state.snapshot.entries.append(removed.entry)
            state.snapshot.bindings = state.snapshot.bindings.binding(connection: name, to: removed.binding)
            Self.refile(&state.snapshot)
        }
    }

    package func eraseValues(of name: String, revoking background: TaskBag) async throws(ConnectionsBookError) {
        state.withLock { state in
            state.values = state.values.filter { $0.connection != name }
            state.erased.append(name)
        }
    }

    package func recoverMoves() async {}

    package func removeLeftValues() async {
        if let meanwhile = beforeLeftValues.withLock({ $0.take() }) { await meanwhile() }
        state.withLock { state in
            guard state.leftRemovals == 0 else { return }
            let names = Set(state.snapshot.entries.map(\.name))
            state.values = state.values.filter { names.contains($0.connection) }
            state.leftRemovals += 1
        }
    }

    /// Renames a connection with its values: a plain secret's value goes by its short name.
    private static func rename(
        _ name: String,
        to newName: String,
        in state: inout State
    ) throws(ConnectionsBookError) -> [ConnectionRename] {
        guard let index = state.snapshot.entries.firstIndex(where: { $0.name == name }) else {
            throw ConnectionsBookError("\(name) is not there.")
        }
        guard state.snapshot.entry(named: newName) == nil else { throw ConnectionsBookError("\(newName) is taken.") }
        var entry = state.snapshot.entries[index]
        let isPlain = entry.shown?.kind == .secret
        entry.name = newName
        entry.current?.name = newName
        entry.allowed?.name = newName
        state.snapshot.entries[index] = entry
        state.values = Set(
            state.values.map { key in
                guard key.connection == name else { return key }
                return SecretKey(connection: newName, name: isPlain ? ConnectionName.short(of: newName) : key.name)
            }
        )
        let renames = [ConnectionRename(from: name, to: newName)]
        state.snapshot.bindings = state.snapshot.bindings.renamed(connections: renames)
        refile(&state.snapshot)
        return renames
    }

    private static func refile(_ snapshot: inout ConnectionsSnapshot) {
        snapshot.folders = ConnectionFolder.derived(snapshot.folders, connections: snapshot.shownConnections)
    }
}
