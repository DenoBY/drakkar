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

    /// Renames a connection with its values and its Allow.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - newName: Its new full name.
    ///   - freeing: Clears the new name before the values move there.
    /// - Returns: The new names.
    func rename(_ name: String, to newName: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Moves a connection to the end of the folder `folder`, or with `nil` out of folders.
    ///
    /// - Parameters:
    ///   - connection: The connection.
    ///   - folder: The folder, which is there; `nil` for none.
    ///   - freeing: Clears the new name before the values move there.
    /// - Returns: The new names.
    func move(_ connection: String, toFolder folder: String?, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Makes the folder `name`, moving `connection` into it.
    ///
    /// - Parameters:
    ///   - name: The folder's name as asked.
    ///   - connection: The connection.
    ///   - freeing: Clears the new name before the values move there.
    /// - Returns: The new names.
    func addFolder(_ name: String, moving connection: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Binds a connection to the agents of projects beside its folder's.
    func bind(connection: String, to binding: ConnectionBinding) async throws(ConnectionsBookError)

    /// Deletes a connection from the files; its values stay, for ``restore(_:)``, until ``eraseValues(of:)``.
    ///
    /// - Returns: What puts it back.
    func remove(_ name: String) async throws(ConnectionsBookError) -> RemovedConnection

    /// Puts back a deleted connection as it stood: what was allowed runs again, what waited for Allow waits.
    ///
    /// - Throws: ``ConnectionsBookError``; a name taken meanwhile changes nothing.
    func restore(_ removed: RemovedConnection) async throws(ConnectionsBookError)

    /// Erases the values of the deleted connection `name`.
    func eraseValues(of name: String) async throws(ConnectionsBookError)

    /// Erases, once a launch, the values no connection names, such as a delete's whose Undo outlived the last one; a
    /// later call waits for that.
    ///
    /// A change that keeps values outside the files' names, a delete waiting for Undo among them, waits for it first,
    /// else it would erase them.
    func removeLeftValues() async
}

/// Clears the names a change gives connections before their values move there: a deleted connection's values kept for
/// its Undo would go along.
package typealias ConnectionNamesFreeing = @Sendable ([String]) async throws(ConnectionsBookError) -> Void

/// A connection deleted with its values kept, as its Undo puts it back.
package struct RemovedConnection: Sendable, Hashable {
    /// How long the Undo of a deleted connection works, its values kept.
    package static let undoWindow = Duration.seconds(120)

    package var entry: ConnectionEntry
    /// Where it stood in the list, `nil` for the end of it.
    package var place: ConnectionListPlace?
    /// Its own binding.
    package var binding: ConnectionBinding

    package init(entry: ConnectionEntry, place: ConnectionListPlace?, binding: ConnectionBinding) {
        self.entry = entry
        self.place = place
        self.binding = binding
    }
}

/// Why a machine could not read or change its connections, in words for the agent and the user; never a value.
package struct ConnectionsBookError: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    package var sentence: String

    package init(_ sentence: String) {
        self.sentence = sentence
    }

    package var description: String { sentence }

    /// Why a deleted connection's name can't be used yet: its values stayed.
    package static func deletedValuesStayed(_ name: String, _ failure: ConnectionsBookError) -> Self {
        Self("The values of the deleted \(name) are still in Keychain: \(failure.sentence)")
    }
}
