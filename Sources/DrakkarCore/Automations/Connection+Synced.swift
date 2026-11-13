import DrakkarModel
import Foundation

extension Connection {
    /// The connection as a machine that syncs connections keeps it: its definition as this Mac's file of allowed
    /// connections writes it, `${NAME}` for each secret.
    ///
    /// - Parameter project: The root, on that machine, of the project the connection's folder is bound to; `nil` for
    ///   every project.
    /// - Returns: The connection as the machine keeps it.
    /// - Throws: When the connection does not encode.
    package func synced(project: String?) throws -> SyncedConnection {
        SyncedConnection(name: name, definition: try JSONValue(encoding: self), project: project)
    }

    /// The connection a machine keeps.
    ///
    /// - Throws: `DecodingError` when the definition is not a connection this Drakkar reads.
    package init(synced: SyncedConnection) throws {
        self = try synced.definition.decode(Connection.self)
    }
}
