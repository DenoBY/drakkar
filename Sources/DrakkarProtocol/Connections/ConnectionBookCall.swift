import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `connectionBook.*` group: Settings › Connections reading and changing the user's Mac's own
/// connections through its engine, the same book the agents' connection tools change.
///
/// Only the engine of a machine whose connections are its own answers it, the user's Mac's. Values go only to the
/// engine, as ``SecretValue``: no answer and no event carries one, a secret is only set or not. The method is
/// `connectionBook.<name>`; its params are the call itself.
package enum ConnectionBookCall: Codable, Hashable, Sendable {
    /// The connections with what waits for Allow: ``ConnectionsSnapshot``, streamed.
    case view
    /// Whether the secrets have a value, by connection and secret: `[String: [String: Bool]]`; one Keychain can't tell
    /// of is left out.
    case secretsSet(secrets: [String: [String]])
    /// Saves what the user wrote in a form: ``ConnectionSaveResult``.
    case save(connection: Connection, replacing: Connection?)
    /// Allows the version the user was shown, if the file still holds it.
    case allow(name: String, shown: Connection?)
    case allowRequest(shown: ShownConnectionRequest, users: [ConnectionUser]?)
    case declineRequest(shown: ShownConnectionRequest)
    /// Renames a connection with its values: `[ConnectionRename]`.
    case rename(name: String, to: String)
    /// Makes a folder, empty or with a connection moved into it: `[ConnectionRename]`.
    case addFolder(name: String, moving: String?)
    /// Renames a folder: `[ConnectionRename]`.
    case renameFolder(name: String, to: String)
    /// Deletes a folder, its connections staying outside folders: `[ConnectionRename]`.
    case deleteFolder(name: String)
    /// Moves a connection to the end of a folder, `nil` for outside folders: `[ConnectionRename]`.
    case file(connection: String, folder: String?)
    /// Moves a connection or a folder to another place in the list: `[ConnectionRename]`.
    case move(item: ConnectionListItem, place: ConnectionListPlace)
    /// Binds a connection or a folder to the agents of projects.
    case bind(target: ConnectionListItem, binding: ConnectionBinding)
    /// Deletes a connection, its Undo working until the answer's ``ConnectionDeletion/until``.
    case delete(name: String)
    /// Puts back a deleted connection whose Undo works.
    case undoDelete(name: String)
    /// Keeps values of a connection's secrets.
    case setValues(connection: String, values: [String: SecretValue])
    /// Writes the values of connections about to be added: ``ConnectionStaging``, which ``commit`` saves and
    /// ``takeBack`` undoes.
    case stageAdditions(additions: [ConnectionAddition])
    /// Writes an SSH connection's new key and passphrase, keeping what they had: ``ConnectionStaging``, which
    /// ``commit`` saves with `connection` in place of `replacing` and ``takeBack`` puts back.
    case stageKey(connection: Connection, replacing: Connection?, values: [String: SecretValue])
    /// Saves what a staging wrote the values of; a failed save puts the values back.
    case commit(staging: UUID)
    /// Undoes what a staging wrote: the form was closed.
    case takeBack(staging: UUID)
    /// Adds a server from another program's settings with its values.
    case importConnection(connection: Connection, values: [String: SecretValue])
    /// Notes calls in the Mac's journal of calls: `[String: ConnectionCallRecord]`, what it holds after each it took.
    case noteCalls(calls: [String: ConnectionCallRecord], machine: String?)

    /// The method's name.
    package var method: String {
        switch self {
        case .view: "connectionBook.view"
        case .secretsSet: "connectionBook.secretsSet"
        case .save: "connectionBook.save"
        case .allow: "connectionBook.allow"
        case .allowRequest: "connectionBook.request.allow"
        case .declineRequest: "connectionBook.request.decline"
        case .rename: "connectionBook.rename"
        case .addFolder: "connectionBook.folder.add"
        case .renameFolder: "connectionBook.folder.rename"
        case .deleteFolder: "connectionBook.folder.delete"
        case .file: "connectionBook.file"
        case .move: "connectionBook.move"
        case .bind: "connectionBook.bind"
        case .delete: "connectionBook.delete"
        case .undoDelete: "connectionBook.undoDelete"
        case .setValues: "connectionBook.values.set"
        case .stageAdditions: "connectionBook.stage.add"
        case .stageKey: "connectionBook.stage.key"
        case .commit: "connectionBook.stage.commit"
        case .takeBack: "connectionBook.stage.takeBack"
        case .importConnection: "connectionBook.import"
        case .noteCalls: "connectionBook.calls.note"
        }
    }

    /// True for a call that changes the connections: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .view, .secretsSet: false
        default: true
        }
    }
}

extension ConnectionBookCall: NamedCall {}

extension ConnectionBookCall: CustomStringConvertible {
    package var description: String { method }
}

/// A connection the user adds, with the values typed for its `${NAME}`s.
package struct ConnectionAddition: Codable, Hashable, Sendable {
    package var connection: Connection
    package var values: [String: SecretValue]

    package init(connection: Connection, values: [String: SecretValue]) {
        self.connection = connection
        self.values = values
    }
}

/// Values written for a form not saved yet: the engine undoes them on ``ConnectionBookCall/takeBack(staging:)``, or by
/// itself when no ``ConnectionBookCall/commit(staging:)`` comes within ``ConnectionStaging/lifetime``.
package struct ConnectionStaging: Codable, Hashable, Sendable {
    /// How long the engine keeps a staging for its commit.
    package static let lifetime = Duration.seconds(60)

    package var id: UUID

    package init(id: UUID) {
        self.id = id
    }
}

/// The user's Mac's own connections, through `connectionBook.*` of its engine.
package struct HostConnectionBook: Sendable {
    let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// The connections with what waits for Allow.
    package func view() async throws(HostError) -> ConnectionsSnapshot {
        let call = ConnectionBookCall.view
        let opened = try await client.open(
            RPCMethod<ConnectionBookCall, StreamedAnswer>(call.method, changesState: false),
            call
        )
        return try await StreamedAnswer.read(ConnectionsSnapshot.self, from: opened.stream)
    }

    /// Whether the secrets have a value, by connection and secret; one Keychain can't tell of is left out.
    package func secretsSet(_ secrets: [String: [String]]) async throws(HostError) -> [String: [String: Bool]] {
        try await call(.secretsSet(secrets: secrets), as: [String: [String: Bool]].self)
    }

    /// Saves what the user wrote in a form.
    package func save(_ connection: Connection, replacing shown: Connection?) async throws(HostError)
        -> ConnectionSaveResult
    {
        try await call(.save(connection: connection, replacing: shown), as: ConnectionSaveResult.self)
    }

    /// Allows the version the user was shown.
    package func allow(_ name: String, shown: Connection?) async throws(HostError) {
        _ = try await call(.allow(name: name, shown: shown), as: Empty.self)
    }

    /// - Returns: When the Undo of the deletion it asked for ends; `nil` for another change.
    package func allow(_ shown: ShownConnectionRequest, users: [ConnectionUser]?) async throws(HostError) -> Date? {
        try await call(.allowRequest(shown: shown, users: users), as: ConnectionDeletion?.self)?.until.date
    }

    /// - Returns: When the Undo of the connection that went with it ends; `nil` when none did.
    package func decline(_ shown: ShownConnectionRequest) async throws(HostError) -> Date? {
        try await call(.declineRequest(shown: shown), as: ConnectionDeletion?.self)?.until.date
    }

    /// Renames a connection with its values.
    package func rename(_ name: String, to newName: String) async throws(HostError) -> [ConnectionRename] {
        try await call(.rename(name: name, to: newName), as: [ConnectionRename].self)
    }

    /// Makes a folder, empty or with `connection` moved into it.
    package func addFolder(_ name: String, moving connection: String?) async throws(HostError) -> [ConnectionRename] {
        try await call(.addFolder(name: name, moving: connection), as: [ConnectionRename].self)
    }

    /// Renames a folder.
    package func renameFolder(_ name: String, to newName: String) async throws(HostError) -> [ConnectionRename] {
        try await call(.renameFolder(name: name, to: newName), as: [ConnectionRename].self)
    }

    /// Deletes a folder, its connections staying outside folders.
    package func deleteFolder(_ name: String) async throws(HostError) -> [ConnectionRename] {
        try await call(.deleteFolder(name: name), as: [ConnectionRename].self)
    }

    /// Moves a connection to the end of `folder`, `nil` for outside folders.
    package func file(_ connection: String, in folder: String?) async throws(HostError) -> [ConnectionRename] {
        try await call(.file(connection: connection, folder: folder), as: [ConnectionRename].self)
    }

    /// Moves a connection or a folder to another place in the list.
    package func move(_ item: ConnectionListItem, to place: ConnectionListPlace) async throws(HostError)
        -> [ConnectionRename]
    {
        try await call(.move(item: item, place: place), as: [ConnectionRename].self)
    }

    /// Binds a connection or a folder to the agents of projects.
    package func bind(_ target: ConnectionListItem, to binding: ConnectionBinding) async throws(HostError) {
        _ = try await call(.bind(target: target, binding: binding), as: Empty.self)
    }

    /// Deletes a connection.
    ///
    /// - Returns: When its Undo ends.
    package func delete(_ name: String) async throws(HostError) -> Date {
        try await call(.delete(name: name), as: ConnectionDeletion.self).until.date
    }

    /// Puts back a deleted connection whose Undo works.
    package func undoDelete(_ name: String) async throws(HostError) {
        _ = try await call(.undoDelete(name: name), as: Empty.self)
    }

    /// Keeps values of the secrets of `connection`.
    package func setValues(_ values: [String: SecretValue], in connection: String) async throws(HostError) {
        _ = try await call(.setValues(connection: connection, values: values), as: Empty.self)
    }

    /// Writes the values of connections about to be added.
    package func stage(_ additions: [ConnectionAddition]) async throws(HostError) -> ConnectionStaging {
        try await call(.stageAdditions(additions: additions), as: ConnectionStaging.self)
    }

    /// Writes an SSH connection's new key values, keeping what they had.
    package func stageKey(
        _ values: [String: SecretValue],
        of connection: Connection,
        replacing shown: Connection?
    ) async throws(HostError) -> ConnectionStaging {
        try await call(.stageKey(connection: connection, replacing: shown, values: values), as: ConnectionStaging.self)
    }

    /// Saves what `staging` wrote the values of.
    package func commit(_ staging: ConnectionStaging) async throws(HostError) {
        _ = try await call(.commit(staging: staging.id), as: Empty.self)
    }

    /// Undoes what `staging` wrote.
    package func takeBack(_ staging: ConnectionStaging) async throws(HostError) {
        _ = try await call(.takeBack(staging: staging.id), as: Empty.self)
    }

    /// Adds a server from another program's settings with its values.
    package func importConnection(_ connection: Connection, values: [String: SecretValue]) async throws(HostError) {
        _ = try await call(.importConnection(connection: connection, values: values), as: Empty.self)
    }

    /// Notes calls in the Mac's journal of calls.
    ///
    /// - Parameters:
    ///   - calls: The last call of each connection.
    ///   - machine: The server that made them, `nil` for the Mac's own.
    /// - Returns: What the journal holds after each call it took.
    /// - Throws: `HostError` when the host did not note them.
    package func noteCalls(_ calls: [String: ConnectionCallRecord], madeOn machine: String?) async throws(HostError)
        -> [String: ConnectionCallRecord]
    {
        try await call(.noteCalls(calls: calls, machine: machine), as: [String: ConnectionCallRecord].self)
    }

    private func call<Result: Codable & Sendable>(_ call: ConnectionBookCall, as type: Result.Type)
        async throws(HostError) -> Result
    {
        try await client.call(RPCMethod<ConnectionBookCall, Result>(call.method, changesState: call.changesState), call)
    }
}
