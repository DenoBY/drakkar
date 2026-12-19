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
    }

    package let state: Mutex<State>
    package let gateway: any ConnectionGateway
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

    package func secretsSet(of connections: [Connection]) async -> [String: [String: Bool]] {
        let values = state.withLock { $0.values }
        var set: [String: [String: Bool]] = [:]
        for connection in connections {
            for secret in connection.secretNames {
                set[connection.name, default: [:]][secret] = values.contains(
                    SecretKey(connection: connection.name, name: secret)
                )
            }
        }
        return set
    }

    package func callRecords() -> [String: ConnectionCallRecord] { [:] }

    package var callJournal: URL? { nil }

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

    package func rename(_ name: String, to newName: String) async throws(ConnectionsBookError) -> [ConnectionRename] {
        try state.withLock { state throws(ConnectionsBookError) -> [ConnectionRename] in
            try Self.rename(name, to: newName, in: &state)
        }
    }

    package func move(_ connection: String, toFolder folder: String?) async throws(ConnectionsBookError)
        -> [ConnectionRename]
    {
        let newName = ConnectionName.full(ConnectionName.short(of: connection), in: folder)
        return try state.withLock { state throws(ConnectionsBookError) -> [ConnectionRename] in
            try Self.rename(connection, to: newName, in: &state)
        }
    }

    package func addFolder(_ name: String, moving connection: String) async throws(ConnectionsBookError)
        -> [ConnectionRename]
    {
        let newName = ConnectionName.full(ConnectionName.short(of: connection), in: name)
        return try state.withLock { state throws(ConnectionsBookError) -> [ConnectionRename] in
            state.snapshot.folders.append(ConnectionFolder(name: name))
            return try Self.rename(connection, to: newName, in: &state)
        }
    }

    package func bind(connection: String, to binding: ConnectionBinding) async throws(ConnectionsBookError) {
        state.withLock { $0.snapshot.bindings = $0.snapshot.bindings.binding(connection: connection, to: binding) }
    }

    package func remove(_ name: String) async throws(ConnectionsBookError) {
        try state.withLock { state throws(ConnectionsBookError) in
            guard state.snapshot.entry(named: name) != nil else { throw ConnectionsBookError("\(name) is not there.") }
            state.snapshot.entries.removeAll { $0.name == name }
            state.snapshot.bindings = state.snapshot.bindings.removing(connection: name)
            state.removed.append(name)
            Self.refile(&state.snapshot)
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
