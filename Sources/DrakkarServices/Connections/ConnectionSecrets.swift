import DrakkarCore
import Foundation

/// The secret values of one connection, for starting it.
///
/// Like ``DrakkarCore/Connection`` it prints and reflects nothing but the names.
package struct ConnectionSecretSet: Sendable, Hashable {
    /// The values by secret name.
    package let values: [String: String]

    package init(values: [String: String]) {
        self.values = values
    }

    /// Returns `text` with each value hidden, for text that comes from outside, such as a server's stderr.
    package func hiding(in text: String) -> String {
        // Longest first: a value inside another must not leave the rest of the longer one readable.
        values.values
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
            .reduce(text) { $0.replacing($1, with: "••••") }
    }
}

extension ConnectionSecretSet: CustomStringConvertible, CustomReflectable {
    package var description: String { "secrets: \(values.keys.sorted().joined(separator: ", "))" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Why a connection cannot be started, in words for the person who can fix it.
package enum ConnectionRefusal: Error, Sendable, Hashable, CustomStringConvertible {
    case noSuchConnection(String)
    /// No allowed version exists, so nothing of it may run.
    case waitsForAllow(String)
    case secretMissing(connection: String, secret: String)
    case keychain(connection: String, KeychainError)
    /// A plain secret: there is nothing to connect to.
    case notAServer(String)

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

/// The secret values of connections in Keychain, one item per connection and secret name.
///
/// The same name in two connections is two items, so a config never gets another connection's value by naming it.
/// Values come only from the user; nothing here logs them.
package struct ConnectionSecrets: Sendable {
    /// The name a pasted SSH key is kept under.
    package static let sshKeyName = "SSH_PRIVATE_KEY"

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

    /// Moves every value of a connection to its new name.
    ///
    /// A plain secret is named after its connection, so its own item takes the new name twice.
    ///
    /// - Parameters:
    ///   - name: The current name.
    ///   - newName: The new name.
    ///   - isPlainSecret: Whether the connection is a plain secret.
    /// - Throws: `ConnectionSecretError`.
    func move(from name: String, to newName: String, isPlainSecret: Bool) async throws(ConnectionSecretError) {
        do throws(KeychainError) {
            for account in try await accounts(of: name) {
                guard let value = try await keychain.value(of: account) else { continue }
                let secret = String(account.dropFirst(name.count + 1))
                let newSecret = isPlainSecret && secret == name ? newName : secret
                try await keychain.store(value, for: Self.account(connection: newName, secret: newSecret))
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

    private func accounts(of connection: String) async throws(KeychainError) -> [String] {
        let prefix = "\(connection)/"
        return try await keychain.accounts().filter { account in
            // The rest must be one name: `a/b/C` belongs to the connection `a/b`, never to `a`.
            account.hasPrefix(prefix) && SecretReference.isValidName(account.dropFirst(prefix.count))
        }
    }
}
