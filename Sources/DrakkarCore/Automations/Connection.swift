import DrakkarModel
import Foundation

/// A server started by a command, talking over its standard input and output.
package struct MCPStdioServer: Sendable, Hashable {
    package var command: String
    package var args: [String]
    package var env: [String: String]

    package init(command: String, args: [String] = [], env: [String: String] = [:]) {
        self.command = command
        self.args = args
        self.env = env
    }
}

/// A server reached by URL.
package struct MCPHTTPServer: Sendable, Hashable {
    package var url: String
    package var headers: [String: String]

    package init(url: String, headers: [String: String] = [:]) {
        self.url = url
        self.headers = headers
    }
}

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

    package init(host: String, port: Int = 22, user: String, key: Key) {
        self.host = host
        self.port = port
        self.user = user
        self.key = key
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

    package init(name: String, kind: ConnectionKind) {
        self.name = name
        self.kind = kind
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

extension MCPStdioServer: CustomStringConvertible, CustomReflectable {
    package var description: String { "MCP stdio server" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

extension MCPHTTPServer: CustomStringConvertible, CustomReflectable {
    package var description: String { "MCP HTTP server" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

extension SSHServer: CustomStringConvertible, CustomReflectable {
    package var description: String { "SSH server" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}
