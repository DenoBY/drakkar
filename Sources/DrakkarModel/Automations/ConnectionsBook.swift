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

    /// Whether each of the secrets has a value, by connection and secret; a secret the machine can't tell of is left
    /// out.
    ///
    /// - Parameter secrets: The secrets' names, by connection.
    /// - Returns: Whether each has a value.
    func secretsSet(of secrets: [String: [String]]) async -> [String: [String: Bool]]

    /// Calls the connections for the machine's agents.
    var gateway: any ConnectionGateway { get }

    /// The last call of each connection, by name.
    func callRecords() -> [String: ConnectionCallRecord]

    /// The file the calls of every process of the machine are kept in, `nil` for none.
    var callJournal: URL? { get }

    /// The file of the connections agents and editors write besides the engine, whose changes the engine tells its
    /// clients; `nil` for none.
    var connectionsFile: URL? { get }

    /// The plain secrets the agents of `target` start with, by variable.
    func environment(for target: ConnectionTarget) async -> [String: String]
}

extension ConnectionsBook {
    /// Whether each secret of each of `connections` has a value, by connection and secret; a secret the machine can't
    /// tell of is left out.
    package func secretsSet(of connections: [Connection]) async -> [String: [String: Bool]] {
        let secrets = Dictionary(connections.map { ($0.name, $0.secretNames) }) { first, _ in first }
        return await secretsSet(of: secrets)
    }
}

/// The changes the agents' connection tools and the user's Settings › Connections make on the machine whose
/// connections they are, through its engine.
///
/// Values only come in: of a secret it tells whether it is set, and ``SecretValuesBefore`` stays on the machine.
package protocol ConnectionsBookEdits: Sendable {
    /// Keeps what an agent asks for, for the user's answer: what works stays as it is, a new connection is written and
    /// does not work.
    ///
    /// - Parameters:
    ///   - connection: The settings, with `${NAME}` for secrets.
    ///   - author: The agent, which the yellow block names.
    ///   - asNew: Whether it adds a connection: one of its name saved meanwhile is refused, not changed.
    /// - Returns: The request that waits; `nil` when the connection is that way already.
    /// - Throws: ``ConnectionsBookError`` with why it was not saved.
    func ask(_ connection: Connection, by author: AgentChangeAuthor, asNew: Bool) async throws(ConnectionsBookError)
        -> ConnectionRequest?

    func askDelete(_ name: String, by author: AgentChangeAuthor) async throws(ConnectionsBookError)
        -> ConnectionRequest

    /// Makes the change `shown` asks for, the user's Allow, but a deletion, which is ``remove(_:answering:)``.
    ///
    /// - Throws: ``ConnectionsBookError/changedSinceShown(_:)`` when the request or the connection changed since.
    func allowRequest(_ shown: ShownConnectionRequest) async throws(ConnectionsBookError)

    /// Forgets the request `shown` about a connection that works, and the values of the secrets it alone names.
    ///
    /// - Throws: ``ConnectionsBookError/changedSinceShown(_:)`` when another took its place.
    func declineRequest(_ shown: ShownConnectionRequest) async throws(ConnectionsBookError)

    /// Renames a connection with its values and its Allow.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - newName: Its new full name.
    ///   - freeing: Clears the new name before the values move there.
    /// - Returns: The new names.
    /// - Throws: ``ConnectionsBookError`` with why it was refused.
    func rename(_ name: String, to newName: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Moves a connection to the end of the folder `folder`, or with `nil` out of folders.
    ///
    /// - Parameters:
    ///   - connection: The connection.
    ///   - folder: The folder, which is there; `nil` for none.
    ///   - freeing: Clears the new name before the values move there.
    /// - Returns: The new names.
    /// - Throws: ``ConnectionsBookError`` with why it was refused.
    func move(_ connection: String, toFolder folder: String?, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Makes the folder `name`, empty or moving `connection` into it.
    ///
    /// - Parameters:
    ///   - name: The folder's name as asked.
    ///   - connection: The connection, `nil` for an empty folder.
    ///   - freeing: Clears the new name before the values move there.
    /// - Returns: The new names.
    /// - Throws: ``ConnectionsBookError`` with why it was refused.
    func addFolder(_ name: String, moving connection: String?, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Renames a folder; its connections take the new name.
    ///
    /// - Returns: The connections' new names.
    func renameFolder(_ name: String, to newName: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Deletes a folder; its connections stay outside folders under the names they have in it.
    ///
    /// - Returns: The connections' new names.
    func removeFolder(_ name: String, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Moves a connection or a folder to another place in the list.
    ///
    /// - Returns: The connection's new name when it changed folder.
    func move(_ item: ConnectionListItem, to place: ConnectionListPlace, freeing: @escaping ConnectionNamesFreeing)
        async throws(ConnectionsBookError) -> [ConnectionRename]

    /// Binds a connection to the agents of projects beside its folder's.
    func bind(connection: String, to binding: ConnectionBinding) async throws(ConnectionsBookError)

    /// Binds a folder to the agents of projects.
    func bind(folder: String, to binding: ConnectionBinding) async throws(ConnectionsBookError)

    /// Saves what the user wrote in a form.
    ///
    /// - Parameters:
    ///   - connection: The settings, under the name they are saved as.
    ///   - shown: What the form showed for that name, `nil` when it adds one.
    /// - Returns: Whether it runs now or waits for Allow, the file having changed outside the form.
    /// - Throws: ``ConnectionsBookError`` with why it was refused.
    func save(_ connection: Connection, replacing shown: Connection?) async throws(ConnectionsBookError)
        -> ConnectionSaveResult

    /// Allows the version the user was shown, if the file still holds it.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - shown: What the yellow block showed; `nil` for a connection that left the file.
    /// - Throws: ``ConnectionsBookError`` with why it was refused.
    func allow(_ name: String, shown: Connection?) async throws(ConnectionsBookError)

    /// Adds a server the user chose in Import, its values first.
    func add(_ imported: ImportedConnection) async throws(ConnectionsBookError)

    /// Keeps values of secrets of `connection`, by secret.
    func setValues(_ values: [String: SecretValue], in connection: String) async throws(ConnectionsBookError)

    /// The values `secrets` of `connection` have now, to put back with ``putBack(_:)``.
    func values(of secrets: [String], in connection: String) async throws(ConnectionsBookError) -> SecretValuesBefore

    /// Gives the secrets the values they had, removing those that had none; a failure is only logged.
    func putBack(_ before: SecretValuesBefore) async

    /// Notes calls in the machine's journal of calls.
    ///
    /// - Parameters:
    ///   - calls: The last call of each connection.
    ///   - machine: The server that made them, its name put after the caller, unless the journal holds a later one;
    ///     `nil` for this machine's own, kept as they come.
    /// - Returns: What the journal holds of each connection after a call it took.
    func noteCalls(_ calls: [String: ConnectionCallRecord], madeOn machine: String?) async
        -> [String: ConnectionCallRecord]

    /// Deletes a connection from the files; its values stay, for ``restore(_:)``, until ``eraseValues(of:revoking:)``.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - shown: The agent's request the user answers with it, refused when it or the connection changed since; `nil`
    ///     for the user's own delete.
    /// - Returns: What puts it back.
    /// - Throws: ``ConnectionsBookError``.
    func remove(_ name: String, answering shown: ShownConnectionRequest?) async throws(ConnectionsBookError)
        -> RemovedConnection

    /// Puts back a deleted connection as it stood: what was allowed runs again, what waited for Allow waits.
    ///
    /// - Throws: ``ConnectionsBookError``; a name taken meanwhile changes nothing.
    func restore(_ removed: RemovedConnection) async throws(ConnectionsBookError)

    /// Erases the values of the deleted connection `name`; what it still asks of a server, such as revoking a
    /// sign-in, follows in `background`, the caller's work that its stop waits for.
    func eraseValues(of name: String, revoking background: TaskBag) async throws(ConnectionsBookError)

    /// Puts the values of renames a crash stopped halfway under the names the files hold, once a launch; a later call
    /// waits for that.
    func recoverMoves() async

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
    /// The agent's request about it that waited; `nil` for none, and for the one its deletion answered with Allow.
    package var request: ConnectionRequest?

    package init(
        entry: ConnectionEntry,
        place: ConnectionListPlace?,
        binding: ConnectionBinding,
        request: ConnectionRequest? = nil
    ) {
        self.entry = entry
        self.place = place
        self.binding = binding
        self.request = request
    }
}

/// Why a machine could not read or change its connections, in words for the agent and the user; never a value.
package struct ConnectionsBookError: Error, Sendable, Hashable, Codable, UserFacingError, CustomStringConvertible {
    package var sentence: String

    package init(_ sentence: String) {
        self.sentence = sentence
    }

    package var description: String { sentence }

    /// Why a connection can't take a name another one has.
    package static func nameTaken(_ name: String) -> Self {
        Self("There is already a connection \(name). Choose another name.")
    }

    package static func changedSinceShown(_ name: String) -> Self {
        Self("\(name) changed after it was shown. Look at it again.")
    }

    /// Why a deleted connection's name can't be used yet: its values stayed.
    package static func deletedValuesStayed(_ name: String, _ failure: ConnectionsBookError) -> Self {
        Self("The values of the deleted \(name) are still in Keychain: \(ErrorText.of(failure))")
    }
}
