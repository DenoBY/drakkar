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
