import DrakkarCore
import DrakkarModel
import Foundation

/// Why a connection cannot be started, in words for the person who can fix it.
package enum ConnectionRefusal: Error, Sendable, Hashable, CustomStringConvertible {
    case noSuchConnection(String)
    /// No allowed version exists, so nothing of it may run.
    case waitsForAllow(String)
    case secretMissing(connection: String, secret: String)
    case keychain(connection: String, KeychainError)
    /// A plain secret: there is nothing to connect to.
    case notAServer(String)
    /// Two connections an agent would know by one name.
    case sameForAgents(String, String)
    /// An automation of a project asked for it, and neither it nor its folder is bound to that project; the words name
    /// no project.
    case notBoundToProject(String)

    package var description: String {
        switch self {
        case .noSuchConnection(let name):
            "There is no connection \(name). Add it in Settings > Connections."
        case .waitsForAllow(let name):
            "\(name) waits for Allow in Settings > Connections: it can't run until you allow it."
        case .secretMissing(let connection, let secret):
            "\(connection): \(secret) has no value yet. Set it in Settings > Connections."
        case .keychain(let connection, let error):
            "\(connection): \(error)"
        case .notAServer(let name):
            "\(name) is a plain secret, not a server."
        case .sameForAgents(let one, let other):
            "\(one) and \(other) can't run together: agents see both as \(ConnectionName.flat(one)). Rename one of "
                + "them in Settings > Connections."
        case .notBoundToProject(let name):
            // Agents read it in the run's record: the project is named only on the user's pages.
            "\(name) isn't bound to this automation's project"
        }
    }
}

/// Why a secret could not be saved or read.
package enum ConnectionSecretError: Error, Sendable, Hashable, CustomStringConvertible {
    case invalidName(String)
    case emptyValue(String)
    case keychain(KeychainError)

    package var description: String {
        switch self {
        case .invalidName(let name): "\(name) can't be a secret's name. Use letters, digits and _."
        case .emptyValue(let name): "\(name) needs a value."
        case .keychain(let error): error.description
        }
    }
}

extension Connection {
    /// The secrets it keeps in Keychain: what its settings refer to and an SSH key pasted by the user.
    package var keychainSecretNames: [String] {
        if case .ssh(let server) = kind, server.key == .stored {
            return secretNames + [ConnectionSecrets.sshKeyName]
        }
        return secretNames
    }
}

/// The secret values of connections in Keychain, one item per connection, by full name, and secret name.
///
/// The same name in two connections is two items, so a config never gets another connection's value by naming it.
/// Values come only from the user; nothing here logs them.
package struct ConnectionSecrets: Sendable {
    /// The name a pasted SSH key is kept under.
    package static let sshKeyName = "SSH_PRIVATE_KEY"
    /// The name a passphrase the user typed for an SSH key is kept under.
    package static let sshPassphraseName = "SSH_KEY_PASSPHRASE"

    private let keychain: any KeychainStore

    package init(keychain: any KeychainStore) {
        self.keychain = keychain
    }

    /// The account of a secret; a secret's name has no `/`, so a split at the last one is never ambiguous.
    static func account(connection: String, secret: String) -> String {
        "\(connection)/\(secret)"
    }

    /// Saves a value the user entered.
    ///
    /// - Parameters:
    ///   - value: The value.
    ///   - secret: The secret's name.
    ///   - connection: The connection's name.
    /// - Throws: `ConnectionSecretError`.
    package func set(_ value: String, for secret: String, in connection: String) async throws(ConnectionSecretError) {
        guard SecretReference.isValidName(secret) else { throw .invalidName(secret) }
        guard !value.isEmpty else { throw .emptyValue(secret) }
        do throws(KeychainError) {
            try await keychain.store(value, for: Self.account(connection: connection, secret: secret))
        } catch {
            throw .keychain(error)
        }
    }

    /// Returns whether the secret has a value, without reading it.
    ///
    /// - Throws: `ConnectionSecretError`.
    package func hasValue(_ secret: String, in connection: String) async throws(ConnectionSecretError) -> Bool {
        do throws(KeychainError) {
            return try await keychain.contains(Self.account(connection: connection, secret: secret))
        } catch {
            throw .keychain(error)
        }
    }

    /// Removes one secret's value.
    ///
    /// - Throws: `ConnectionSecretError`.
    package func remove(_ secret: String, in connection: String) async throws(ConnectionSecretError) {
        do throws(KeychainError) {
            try await keychain.remove(Self.account(connection: connection, secret: secret))
        } catch {
            throw .keychain(error)
        }
    }

    /// Removes every value of a connection, those its settings no longer name too.
    ///
    /// - Throws: `ConnectionSecretError`.
    package func removeAll(of connection: String) async throws(ConnectionSecretError) {
        do throws(KeychainError) {
            for account in try await accounts(of: connection) {
                try await keychain.remove(account)
            }
        } catch {
            throw .keychain(error)
        }
    }

    /// Removes the values of every connection but `kept`, never showing a dialog: nobody asked for this.
    ///
    /// An account that isn't `<connection>/<secret>` was not written here, and stays.
    ///
    /// - Parameter kept: The connections whose values stay.
    /// - Returns: How many values went.
    /// - Throws: `ConnectionSecretError`, for the first that could not go; the rest stay for the next try.
    func removeValues(ofAllBut kept: Set<String>) async throws(ConnectionSecretError) -> Int {
        let quiet = keychain.refusingDialogs()
        var removed = 0
        do throws(KeychainError) {
            for account in try await quiet.accounts() {
                guard let slash = account.lastIndex(of: "/"),
                    SecretReference.isValidName(account[account.index(after: slash)...]),
                    !kept.contains(String(account[..<slash]))
                else { continue }
                try await quiet.remove(account)
                removed += 1
            }
        } catch {
            throw .keychain(error)
        }
        return removed
    }

    /// Moves every value of a connection to its new full name.
    ///
    /// A plain secret's item is named after the connection's name within its folder, so it takes the new one of that.
    ///
    /// - Parameters:
    ///   - name: The current full name.
    ///   - newName: The new full name.
    ///   - isPlainSecret: Whether the connection is a plain secret.
    ///   - keepingNewer: Whether a value already under the new name stays, the moved one going: a value the user
    ///     set since is newer than one a failed rename left behind.
    /// - Throws: `ConnectionSecretError`.
    func move(
        from name: String,
        to newName: String,
        isPlainSecret: Bool,
        keepingNewer: Bool = false
    ) async throws(ConnectionSecretError) {
        let short = ConnectionName.short(of: name)
        do throws(KeychainError) {
            for account in try await accounts(of: name) {
                let secret = String(account.dropFirst(name.count + 1))
                let newSecret = isPlainSecret && secret == short ? ConnectionName.short(of: newName) : secret
                let target = Self.account(connection: newName, secret: newSecret)
                if keepingNewer, try await keychain.contains(target) {
                    try await keychain.remove(account)
                    continue
                }
                guard let value = try await keychain.value(of: account) else { continue }
                try await keychain.store(value, for: target)
                try await keychain.remove(account)
            }
        } catch {
            throw .keychain(error)
        }
    }

    /// Reads the values of exactly `connection`, and of no other.
    ///
    /// - Parameter connection: The connection, whose settings name what is read.
    /// - Returns: Its values.
    /// - Throws: `ConnectionRefusal` naming the first secret without a value or Keychain's reason.
    package func select(for connection: Connection) async throws(ConnectionRefusal) -> ConnectionSecretSet {
        var values: [String: String] = [:]
        for secret in connection.keychainSecretNames {
            let value: String?
            do throws(KeychainError) {
                value = try await keychain.value(of: Self.account(connection: connection.name, secret: secret))
            } catch {
                throw .keychain(connection: connection.name, error)
            }
            guard let value else { throw .secretMissing(connection: connection.name, secret: secret) }
            values[secret] = value
        }
        return ConnectionSecretSet(values: values)
    }

    /// Reads the values of the secrets named of `connection` that Keychain holds; one without a value is left out.
    ///
    /// - Parameters:
    ///   - names: The secrets' names.
    ///   - connection: The connection's full name.
    ///   - asking: Whether Keychain may ask the user; nobody asked for a read that runs by itself.
    /// - Returns: The values, by name.
    /// - Throws: `KeychainError` for the first value Keychain did not give.
    package func values(of names: [String], in connection: String, asking: Bool) async throws(KeychainError)
        -> [String: String]
    {
        let keychain = asking ? keychain : keychain.refusingDialogs()
        var values: [String: String] = [:]
        for name in names {
            if let value = try await keychain.value(of: Self.account(connection: connection, secret: name)) {
                values[name] = value
            }
        }
        return values
    }

    /// Reads the passphrase of the connection's SSH key, `nil` for a key without one.
    ///
    /// Apart from ``select(for:)``, whose values a script can get: this one goes to `ssh` alone.
    ///
    /// - Parameter connection: The connection's name.
    /// - Returns: The passphrase.
    /// - Throws: `ConnectionRefusal.keychain`.
    func sshPassphrase(of connection: String) async throws(ConnectionRefusal) -> String? {
        do throws(KeychainError) {
            return try await keychain.value(of: Self.account(connection: connection, secret: Self.sshPassphraseName))
        } catch {
            throw .keychain(connection: connection, error)
        }
    }

    /// Reads this Mac's sign-in to the connection's server, `nil` when it never signed in or the record is unreadable.
    ///
    /// Apart from ``select(for:)``: its tokens go only to the server, from the channel, never to a config or a script.
    ///
    /// - Parameter connection: The connection's full name.
    /// - Returns: The record.
    /// - Throws: `KeychainError`.
    package func signIn(of connection: String) async throws(KeychainError) -> MCPSignIn? {
        let account = Self.account(connection: connection, secret: MCPSignIn.secretName)
        guard let text = try await keychain.value(of: account) else { return nil }
        return try? JSONDecoder().decode(MCPSignIn.self, from: Data(text.utf8))
    }

    /// Saves this Mac's sign-in to the connection's server, replacing the one before.
    ///
    /// - Throws: `KeychainError`.
    package func setSignIn(_ record: MCPSignIn, of connection: String) async throws(KeychainError) {
        guard let data = try? JSONEncoder().encode(record), let text = String(bytes: data, encoding: .utf8) else {
            throw .notText
        }
        try await keychain.store(text, for: Self.account(connection: connection, secret: MCPSignIn.secretName))
    }

    private func accounts(of connection: String) async throws(KeychainError) -> [String] {
        let prefix = "\(connection)/"
        return try await keychain.accounts().filter { account in
            // The rest must be one name: `a/b/C` belongs to the connection `a/b`, never to `a`.
            account.hasPrefix(prefix) && SecretReference.isValidName(account.dropFirst(prefix.count))
        }
    }
}
