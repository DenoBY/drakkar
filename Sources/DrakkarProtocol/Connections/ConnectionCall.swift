import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `connection.*` group: the copy of the Mac's connections a server keeps for its agents and
/// automations, with their secrets' values.
///
/// Only a host that syncs connections answers it, a server's: the Mac is their source. The host never gives a value
/// back; it lists each secret with the stamp its client gave, so the client tells whether the value it holds is the
/// one there. The method is `connection.<name>`; its params are the call itself.
package enum ConnectionCall: Codable, Hashable, Sendable {
    /// The connections the host keeps: `[SyncedConnection]`, by name.
    case list
    /// Keeps a connection in place of the one of its name.
    case put(SyncedConnection)
    /// Removes connections, the values of their secrets and the host's sign-ins too; a name the host does not keep is
    /// no failure.
    case delete(names: [String])
    /// The secrets the host keeps, without their values: `[StoredSecret]`.
    case secretList
    /// Keeps a secret's value with the stamp the client made of it.
    case secretPut(key: SecretKey, value: String, stamp: String)
    /// Removes secrets' values; one the host does not keep is no failure.
    case secretDelete(keys: [SecretKey])
    /// Looks at the file at `path` on the host, `~/` its home, as an SSH connection's key there: ``SSHKeyCheck``.
    case checkKey(path: String)
    /// The host's own sign-ins to MCP servers, without tokens: `[ConnectionSignInState]`.
    case signInList
    /// Keeps the sign-in the Mac made for the host in place of the one it keeps; the host renews it itself.
    case signInPut(connection: String, record: MCPSignIn)
    /// Signs the host out: revokes the sign-in at its server, as best it can, and drops the tokens; the client stays.
    case signInDelete(connection: String)
    /// Moves the sign-in of a connection the user renamed; one the host does not keep is no failure.
    case signInRename(from: String, to: String)
    /// Has the host offer the client `clientId`, which its authorization server forgot, to no sign-in again; one it
    /// does not keep is no failure.
    case signInClientUnknown(connection: String, clientId: String)

    /// The method's name.
    package var method: String {
        switch self {
        case .list: "connection.list"
        case .put: "connection.put"
        case .delete: "connection.delete"
        case .secretList: "connection.secret.list"
        case .secretPut: "connection.secret.put"
        case .secretDelete: "connection.secret.delete"
        case .checkKey: "connection.checkKey"
        case .signInList: "connection.signIn.list"
        case .signInPut: "connection.signIn.put"
        case .signInDelete: "connection.signIn.delete"
        case .signInRename: "connection.signIn.rename"
        case .signInClientUnknown: "connection.signIn.clientUnknown"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .list, .secretList, .checkKey, .signInList: false
        case .put, .delete, .secretPut, .secretDelete, .signInPut, .signInDelete, .signInRename, .signInClientUnknown:
            true
        }
    }
}

extension ConnectionCall: NamedCall {}

/// What a host found at the path of an SSH connection's key there; it reads nothing of the key's bytes.
package enum SSHKeyCheck: String, Codable, Hashable, Sendable {
    /// A file only its owner reads.
    case ok
    case missing
    /// Something that is not a plain file, such as a folder.
    case notAFile
    /// Its group or other users may read it: `ssh` refuses such a key.
    case readableByOthers
}

/// A secret a host keeps, without its value.
package struct StoredSecret: Codable, Hashable, Sendable {
    package var key: SecretKey
    /// What the client that put the value made of it (``SecretStamp``).
    package var stamp: String

    package init(key: SecretKey, stamp: String) {
        self.key = key
        self.stamp = stamp
    }
}

extension HostError.RefusalReason {
    /// A connection's or secret's name that cannot name a file on the host.
    package static let invalidName = HostError.RefusalReason(rawValue: "invalidName")
}

/// The stamp a client gives a secret's value it sends: a salt and the SHA-256 of the salt and the value, so the
/// client tells later whether the host still holds the value it holds, without the host giving it back.
package enum SecretStamp {
    /// A stamp of `value` with a new salt.
    package static func make(of value: String) -> String {
        make(of: value, salt: UUID().uuidString.lowercased())
    }

    /// True when `stamp` is a stamp of `value`.
    package static func matches(_ stamp: String, _ value: String) -> Bool {
        guard let dot = stamp.firstIndex(of: ".") else { return false }
        return make(of: value, salt: String(stamp[..<dot])) == stamp
    }

    private static func make(of value: String, salt: String) -> String {
        "\(salt).\(SHA256Digest.hex(of: Data((salt + "\u{0}" + value).utf8)))"
    }
}

/// The copy of the Mac's connections on one machine, through `connection.*`.
package struct HostConnections: Sendable {
    let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// The connections the host keeps.
    package func list() async throws(HostError) -> [SyncedConnection] {
        try await call(.list, as: [SyncedConnection].self)
    }

    /// Keeps `connection` in place of the one of its name.
    package func put(_ connection: SyncedConnection) async throws(HostError) {
        _ = try await call(.put(connection), as: Empty.self)
    }

    /// Removes the connections named, their secrets' values and the host's sign-ins too.
    package func delete(_ names: [String]) async throws(HostError) {
        _ = try await call(.delete(names: names), as: Empty.self)
    }

    /// The secrets the host keeps, without their values.
    package func secrets() async throws(HostError) -> [StoredSecret] {
        try await call(.secretList, as: [StoredSecret].self)
    }

    /// Looks at the file at `path` on the host as an SSH connection's key there.
    package func checkKey(_ path: String) async throws(HostError) -> SSHKeyCheck {
        try await call(.checkKey(path: path), as: SSHKeyCheck.self)
    }

    /// Keeps a secret's value, stamped (``SecretStamp``).
    package func putSecret(_ key: SecretKey, value: String, stamp: String) async throws(HostError) {
        _ = try await call(.secretPut(key: key, value: value, stamp: stamp), as: Empty.self)
    }

    /// Removes secrets' values.
    package func deleteSecrets(_ keys: [SecretKey]) async throws(HostError) {
        _ = try await call(.secretDelete(keys: keys), as: Empty.self)
    }

    /// The host's own sign-ins, without tokens.
    package func signIns() async throws(HostError) -> [ConnectionSignInState] {
        try await call(.signInList, as: [ConnectionSignInState].self)
    }

    /// Gives the host the sign-in to `connection` the Mac made for it.
    package func putSignIn(_ record: MCPSignIn, of connection: String) async throws(HostError) {
        _ = try await call(.signInPut(connection: connection, record: record), as: Empty.self)
    }

    /// Signs the host out of `connection`: it revokes the sign-in and keeps the client.
    package func deleteSignIn(of connection: String) async throws(HostError) {
        _ = try await call(.signInDelete(connection: connection), as: Empty.self)
    }

    /// Moves the host's sign-in to a renamed connection.
    package func renameSignIn(from: String, to: String) async throws(HostError) {
        _ = try await call(.signInRename(from: from, to: to), as: Empty.self)
    }

    package func noteClientUnknown(_ clientId: String, of connection: String) async throws(HostError) {
        _ = try await call(.signInClientUnknown(connection: connection, clientId: clientId), as: Empty.self)
    }

    private func call<Result: Codable & Sendable>(_ call: ConnectionCall, as type: Result.Type) async throws(HostError)
        -> Result
    {
        try await client.call(RPCMethod<ConnectionCall, Result>(call.method, changesState: call.changesState), call)
    }
}
