#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The connections of one machine as its engine reads them for its agents: the user's Mac its own, their values in
/// Keychain; a server the copy of the Mac's it keeps.
///
/// No value leaves through it: of a secret it tells only whether it is set, and the agents' environment
/// (``environment(for:)``) goes only to the processes the machine starts.
package protocol ConnectionsBook: Sendable {
    /// The connections, folders and bindings; on a copy of the Mac's, what is there is what runs.
    ///
    /// - Throws: ``ConnectionsBookError`` when the machine can't read them.
    func snapshot() async throws(ConnectionsBookError) -> ConnectionsSnapshot

    /// Whether each secret of each of `connections` has a value, by connection and secret; a secret the machine can't
    /// tell of is left out.
    func secretsSet(of connections: [Connection]) async -> [String: [String: Bool]]

    /// Calls the connections for the machine's agents.
    var gateway: any ConnectionGateway { get }

    /// The last call of each connection, by name.
    func callRecords() -> [String: ConnectionCallRecord]

    /// The file the calls of every process of the machine are kept in, `nil` for none.
    var callJournal: URL? { get }

    /// The plain secrets the agents of `target` start with, by variable.
    func environment(for target: ConnectionTarget) async -> [String: String]

    /// What changes the connections; `nil` on a copy of the Mac's, which only the Mac's sync changes.
    var edits: (any ConnectionsBookEdits)? { get }
}

/// The changes an agent's connection tools make on the machine whose connections they are.
package protocol ConnectionsBookEdits: Sendable {
    /// Saves what an agent proposes: only the file, so it waits for the user's Allow and what was allowed goes on
    /// working.
    ///
    /// - Parameters:
    ///   - connection: The settings, with `${NAME}` for secrets.
    ///   - author: The agent, which the yellow block names.
    ///   - asNew: Whether it adds a connection: one of its name saved meanwhile is refused, not changed.
    /// - Returns: The connection after the save.
    /// - Throws: ``ConnectionsBookError`` with why it was not saved.
    func propose(
        _ connection: Connection,
        by author: AgentChangeAuthor,
        asNew: Bool
    ) async throws(ConnectionsBookError) -> ConnectionEntry?

    /// Renames a connection with its values, its Allow and the automations that use it.
    ///
    /// - Returns: The new names.
    func rename(_ name: String, to newName: String) async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Moves a connection to the end of the folder `folder`, or with `nil` out of folders.
    ///
    /// - Returns: The new names.
    func move(_ connection: String, toFolder folder: String?) async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Makes the folder `name`, moving `connection` into it.
    ///
    /// - Returns: The new names.
    func addFolder(_ name: String, moving connection: String) async throws(ConnectionsBookError)
        -> [ConnectionRename]

    /// Binds a connection to the agents of projects beside its folder's.
    func bind(connection: String, to binding: ConnectionBinding) async throws(ConnectionsBookError)

    /// Deletes a connection.
    func remove(_ name: String) async throws(ConnectionsBookError)
}

/// Why a machine could not read or change its connections, in words for the agent and the user; never a value.
package struct ConnectionsBookError: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    package var sentence: String

    package init(_ sentence: String) {
        self.sentence = sentence
    }

    package var description: String { sentence }
}
