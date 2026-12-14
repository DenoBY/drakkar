import DrakkarModel
import Foundation

/// A host commands run on, with a key the agent never sees.
package struct SSHServer: Sendable, Hashable {
    /// Where the private key is.
    package enum Key: Sendable, Hashable {
        /// A file on this Mac.
        case file(String)
        /// Pasted by the user and kept in Keychain under the connection's name.
        case stored
    }

    package var host: String
    package var port: Int
    package var user: String
    package var key: Key
    /// The path of the key on each server that reaches the host with a key of its own, by the server's host id: this
    /// Mac's key never leaves it, and each path goes only to its server.
    package var machineKeys: [String: String]

    /// The secret a pasted key is kept under.
    package static let keySecretName = "SSH_PRIVATE_KEY"
    /// The secret a passphrase the user typed for the key is kept under.
    package static let passphraseSecretName = "SSH_KEY_PASSPHRASE"

    package init(host: String, port: Int = 22, user: String, key: Key, machineKeys: [String: String] = [:]) {
        self.host = host
        self.port = port
        self.user = user
        self.key = key
        self.machineKeys = machineKeys
    }

    /// Whether `path` can name a key file on a server: whole, from `/` or from the home's `~/`, on one line; a
    /// relative path would be read from a different folder by each of its users.
    package static func isKeyPath(_ path: String) -> Bool {
        (path.hasPrefix("/") || path.hasPrefix("~/")) && path.count > 2 && !path.contains(where: \.isNewline)
    }
}

/// How a connection works; neutral, an agent's adapter puts it in that agent's format.
package enum ConnectionKind: Sendable, Hashable {
    case mcpStdio(MCPStdioServer)
    case mcpHTTP(MCPHTTPServer)
    case ssh(SSHServer)
    /// Only a named secret for scripts, with the connection's name as its name.
    case secret
}

/// Something automations can use: an entry of `connections.json`.
///
/// Settings can hold secrets when pasted as they are, even in a URL or a command's arguments, so
/// neither this type nor its parts print or reflect anything but the name and the kind.
package struct Connection: Sendable, Hashable {
    /// The full name (``ConnectionName``), a tool's prefix as in `primrose.prod-logs.exec`; a plain secret's name in
    /// its folder is its env name there.
    package var name: String
    package var kind: ConnectionKind
    /// The environment of its server, `nil` for none; a plain secret never has one.
    package var environment: ServerEnvironment? {
        didSet { if kind == .secret { environment = nil } }
    }

    package init(name: String, kind: ConnectionKind, environment: ServerEnvironment? = nil) {
        self.name = name
        self.kind = kind
        self.environment = kind == .secret ? nil : environment
    }

    /// The folder it is in, `nil` for the top level.
    package var folder: String? { ConnectionName.folder(of: name) }

    /// The name within its folder.
    package var shortName: String { ConnectionName.short(of: name) }

    /// The secrets its settings refer to as `${NAME}`, each once; a plain secret names itself by its name within its
    /// folder.
    package var secretNames: [String] {
        let names: [String]
        switch kind {
        case .mcpStdio(let server):
            names = ([server.command] + server.args + Self.sortedValues(server.env)).flatMap(SecretReference.names(in:))
        case .mcpHTTP(let server):
            names = ([server.url] + Self.sortedValues(server.headers)).flatMap(SecretReference.names(in:))
        case .ssh:
            names = []
        case .secret:
            names = [shortName]
        }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    /// The secrets Drakkar keeps under a connection's name for itself, with what they are: values are kept by
    /// connection and secret name, and these go only to the channel and to `ssh`, never into a server's settings.
    package static let ownSecrets: [String: String] = [
        MCPSignIn.secretName: "its sign-in",
        SSHServer.keySecretName: "an SSH key",
        SSHServer.passphraseSecretName: "an SSH key's passphrase",
    ]

    /// The first secret of ``ownSecrets`` its server's settings name, `nil` for none.
    package var namedOwnSecret: String? {
        switch kind {
        case .mcpStdio, .mcpHTTP: secretNames.first { Self.ownSecrets[$0] != nil }
        case .ssh, .secret: nil
        }
    }

    /// Whether it is an MCP server whose config sends a key of its own (``MCPHTTPServer/sendsKey``).
    package var sendsKey: Bool {
        guard case .mcpHTTP(let server) = kind else { return false }
        return server.sendsKey
    }

    /// Returns the connection with each `${NAME}` replaced by its value, for starting it.
    ///
    /// - Parameter secrets: The values by name.
    /// - Returns: The connection with its values filled in.
    /// - Throws: `ConnectionConfigError` naming the first secret without a value.
    package func resolving(secrets: [String: String]) throws(ConnectionConfigError) -> Connection {
        if let missing = secretNames.first(where: { secrets[$0] == nil }) {
            throw ConnectionConfigError(
                message: "\(missing) has no value yet.",
                fix: "Set it in its row under the config."
            )
        }
        func filled(_ text: String) -> String {
            SecretReference.substituting(in: text, values: secrets)
        }
        var resolved = self
        switch kind {
        case .mcpStdio(let server):
            resolved.kind = .mcpStdio(
                MCPStdioServer(
                    command: filled(server.command),
                    args: server.args.map(filled),
                    env: server.env.mapValues(filled)
                )
            )
        case .mcpHTTP(let server):
            resolved.kind = .mcpHTTP(MCPHTTPServer(url: filled(server.url), headers: server.headers.mapValues(filled)))
        case .ssh, .secret:
            break
        }
        return resolved
    }

    private static func sortedValues(_ values: [String: String]) -> [String] {
        values.keys.sorted().compactMap { values[$0] }
    }
}

extension Connection: CustomStringConvertible, CustomReflectable {
    package var description: String { "\(name) (\(kind))" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

extension ConnectionKind: CustomStringConvertible, CustomReflectable {
    package var description: String {
        switch self {
        case .mcpStdio: "MCP stdio"
        case .mcpHTTP: "MCP HTTP"
        case .ssh: "SSH"
        case .secret: "secret"
        }
    }

    package var customMirror: Mirror { Mirror(self, children: []) }
}

extension SSHServer: CustomStringConvertible, CustomReflectable {
    package var description: String { "SSH server" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}
