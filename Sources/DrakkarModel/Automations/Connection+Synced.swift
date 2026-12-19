#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension Connection {
    /// The connection as a machine that syncs connections keeps it: its definition as this Mac's file of allowed
    /// connections writes it, `${NAME}` for each secret.
    ///
    /// - Parameter binding: Who it goes to on that machine: the roots there of its projects.
    /// - Returns: The connection as the machine keeps it.
    /// - Throws: When the connection does not encode.
    package func synced(binding: ConnectionBinding) throws -> SyncedConnection {
        SyncedConnection(name: name, definition: try JSONValue(encoding: self), binding: binding)
    }

    /// The connection a machine keeps.
    ///
    /// - Throws: `DecodingError` when the definition is not a connection this Drakkar reads.
    package init(synced: SyncedConnection) throws {
        self = try synced.definition.decode(Connection.self)
    }
}

extension ConnectionsSnapshot {
    /// The connections a machine keeps of the Mac's, as its agents see them: each allowed as it is, bound as the Mac
    /// sent it, in its folder; one this Drakkar does not read is skipped.
    ///
    /// - Parameter synced: The kept connections.
    package init(synced: [SyncedConnection]) {
        var entries: [ConnectionEntry] = []
        var skipped: [SkippedConnection] = []
        var bindings: [String: ConnectionBinding] = [:]
        for kept in synced {
            guard let connection = try? Connection(synced: kept) else {
                skipped.append(SkippedConnection(name: kept.name, kind: kept.definition["kind"]?.stringValue ?? ""))
                continue
            }
            entries.append(ConnectionEntry(name: connection.name, current: connection, allowed: connection))
            bindings[connection.name] = kept.binding
        }
        self.init(
            entries: entries,
            folders: ConnectionFolder.derived([], connections: entries.compactMap(\.allowed)),
            bindings: ConnectionBindings(connections: bindings),
            skipped: skipped
        )
    }
}
