import DrakkarCore
import Foundation

/// A server from another program's settings, in the form Drakkar keeps it.
///
/// Its settings hold `${NAME}`, and the values that were written in place wait in ``secrets`` until the user
/// imports it. It prints and reflects nothing but the name.
package struct ImportedConnection: Sendable, Hashable {
    package let connection: Connection
    package let secrets: ConnectionSecretSet
}

extension ImportedConnection: CustomStringConvertible, CustomReflectable {
    package var description: String { connection.description }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// What a settings file offers to import.
package struct ConnectionImport: Sendable, Hashable {
    /// A server that can't come over, with the reason.
    package struct Skipped: Sendable, Hashable {
        package var name: String
        package var reason: String
    }

    package var connections: [ImportedConnection]
    package var skipped: [Skipped]
}

/// Reads `mcpServers` from another program's settings, in the format ``DrakkarCore/Connection`` pastes; it only reads.
///
/// Every value in `env` and `headers` that has no `${NAME}` moves out, since nothing tells a token from a setting
/// and the file must hold no value. What sits inside `args` or a URL stays: only the user can tell where it starts.
package enum ConnectionImporter {
    /// Returns where Claude Code keeps its own MCP servers; nothing is read until a caller passes it on.
    ///
    /// - Parameter home: The user's home folder.
    /// - Returns: `~/.claude.json`.
    package static func claudeSettingsFile(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appending(path: ".claude.json", directoryHint: .notDirectory)
    }

    /// Reads a settings file.
    ///
    /// - Parameters:
    ///   - file: The file, which is never written.
    ///   - taken: Names that are already connections; those servers are skipped.
    /// - Returns: The servers it offers.
    /// - Throws: `ConnectionConfigError` when the file can't be read at all.
    @concurrent
    package static func read(file: URL, taken: Set<String> = []) async throws(ConnectionConfigError) -> ConnectionImport
    {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw ConnectionConfigError(
                message: "Couldn't read \(file.lastPathComponent).",
                fix: "Check that the file exists and try again."
            )
        }
        return try parse(data, taken: taken)
    }

    /// Reads the text of a settings file; servers are read one by one, so one Drakkar can't use costs only itself.
    ///
    /// - Parameters:
    ///   - data: The file's bytes.
    ///   - taken: Names that are already connections.
    /// - Returns: The servers it offers; a file with no `mcpServers` offers none.
    /// - Throws: `ConnectionConfigError` when it is not JSON.
    static func parse(_ data: Data, taken: Set<String>) throws(ConnectionConfigError) -> ConnectionImport {
        let top: JSONValue
        do {
            top = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw ConnectionConfigError(message: "This settings file is not valid JSON.", fix: "Fix it and try again.")
        }
        var result = ConnectionImport(connections: [], skipped: [])
        guard let block = top["mcpServers"]?.objectValue else { return result }
        var names = Set<String>()
        for serverName in block.keys.sorted() {
            guard let value = block[serverName] else { continue }
            let name = FlowSlug.make(from: serverName, taken: names, fallback: "server", reserved: [])
            names.insert(name)
            if taken.contains(name) {
                result.skipped.append(.init(name: serverName, reason: "There is already a connection \(name)."))
                continue
            }
            do throws(ConnectionConfigError) {
                result.connections.append(try imported(name: name, value))
            } catch {
                result.skipped.append(.init(name: serverName, reason: error.description))
            }
        }
        return result
    }

    private static func imported(
        name: String,
        _ value: JSONValue
    ) throws(ConnectionConfigError) -> ImportedConnection {
        guard let data = try? JSONEncoder().encode(value), let text = String(bytes: data, encoding: .utf8) else {
            throw ConnectionConfigError(message: "\(name) can't be read.", fix: "Add it by hand.")
        }
        var connection = try Connection.parseMCPServer(name: name, text)
        var values: [String: String] = [:]
        switch connection.kind {
        case .mcpStdio(var server):
            server.env = movingValues(of: server.env, into: &values)
            connection.kind = .mcpStdio(server)
        case .mcpHTTP(var server):
            server.headers = movingValues(of: server.headers, into: &values)
            connection.kind = .mcpHTTP(server)
        case .ssh, .secret:
            break
        }
        return ImportedConnection(connection: connection, secrets: ConnectionSecretSet(values: values))
    }

    /// Returns `settings` with each plain value replaced by a reference, the value going to `values`.
    private static func movingValues(
        of settings: [String: String],
        into values: inout [String: String]
    ) -> [String: String] {
        var moved = settings
        for key in settings.keys.sorted() {
            guard let value = settings[key], !value.isEmpty, SecretReference.names(in: value).isEmpty else { continue }
            let secret = secretName(for: key, taken: values)
            values[secret] = value
            moved[key] = "${\(secret)}"
        }
        return moved
    }

    /// An env name made from a variable's or a header's name, unique among `taken`.
    private static func secretName(for key: String, taken: [String: String]) -> String {
        let cleaned = String(key.uppercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
        let base = SecretReference.isValidName(cleaned) ? cleaned : "SECRET_\(cleaned)"
        var name = base
        var suffix = 2
        while taken[name] != nil {
            name = "\(base)_\(suffix)"
            suffix += 1
        }
        return name
    }
}
