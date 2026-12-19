#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a connection's settings cannot be used: what is wrong and what to do about it.
///
/// It may name a server or a key but never quotes a value: the text it describes can hold secrets.
package struct ConnectionConfigError: Error, Sendable, Hashable, Codable, UserFacingError, CustomStringConvertible {
    package var message: String
    package var fix: String

    package init(message: String, fix: String) {
        self.message = message
        self.fix = fix
    }

    package var description: String {
        "\(message) \(fix)"
    }
}

extension Connection {
    /// Reads the `mcpServers` block people paste from a server's README, one connection per server by name.
    ///
    /// Names become kebab-case, each unique in the block. Keys other than the ones Drakkar uses are left
    /// out: READMEs carry settings of other clients.
    ///
    /// - Parameters:
    ///   - text: The JSON with `mcpServers` at its top.
    ///   - fold: A name lowercased and folded to Latin as far as the machine can (``FlowSlug``).
    /// - Returns: The connections, by the servers' names.
    /// - Throws: `ConnectionConfigError` with the reason.
    package static func parseMCPServers(
        _ text: String,
        folding fold: (String) -> String
    ) throws(ConnectionConfigError) -> [Connection] {
        guard case .object(let top) = try parseJSON(text), case .object(let block)? = top["mcpServers"], !block.isEmpty
        else {
            throw ConnectionConfigError(
                message: "No servers here: this JSON has no \"mcpServers\" block.",
                fix: "Paste the whole block from the server's README."
            )
        }
        var connections: [Connection] = []
        var taken = Set<String>()
        for serverName in block.keys.sorted() {
            guard let value = block[serverName] else { continue }
            let name = FlowSlug.make(fromFolded: fold(serverName), taken: taken, fallback: "server", reserved: [])
            taken.insert(name)
            connections.append(Connection(name: name, kind: try serverKind(named: serverName, value)))
        }
        return connections
    }

    /// Reads the JSON of one server, without the `mcpServers` wrapper, as its panel edits it.
    ///
    /// - Parameters:
    ///   - name: The connection's name, which stays as it is.
    ///   - text: The server's JSON.
    /// - Returns: The connection.
    /// - Throws: `ConnectionConfigError` with the reason.
    package static func parseMCPServer(name: String, _ text: String) throws(ConnectionConfigError) -> Connection {
        Connection(name: name, kind: try serverKind(named: name, try parseJSON(text)))
    }

    /// The JSON of an MCP server as its panel edits it, `nil` for other kinds; it holds what was pasted.
    package var mcpServerJSON: String? {
        serverValue.map { Self.printed($0, indent: "") }
    }

    /// Prints JSON the way a server's README does: the program or address first, `"key": value`, two spaces a level.
    private static func printed(_ value: JSONValue, indent: String) -> String {
        let inner = indent + "  "
        switch value {
        case .object(let object) where !object.isEmpty:
            let order = ["command", "args", "env", "url", "headers"]
            let keys = order.filter { object[$0] != nil } + object.keys.filter { !order.contains($0) }.sorted()
            let lines = keys.compactMap { key in
                object[key].map { "\(inner)\(quoted(key)): \(printed($0, indent: inner))" }
            }
            return "{\n\(lines.joined(separator: ",\n"))\n\(indent)}"
        case .array(let items) where !items.isEmpty:
            let lines = items.map { "\(inner)\(printed($0, indent: inner))" }
            return "[\n\(lines.joined(separator: ",\n"))\n\(indent)]"
        case .string(let text):
            return quoted(text)
        default:
            return (try? AutomationJSON.encode(value)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "null"
        }
    }

    private static func quoted(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(text)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "\"\""
    }

    /// Makes an SSH connection, checking what ends up on the command line
    /// (``SSHServer/checked(host:port:user:key:machineKeys:)``).
    ///
    /// - Parameters:
    ///   - name: The name as typed; it becomes kebab-case.
    ///   - host: The host.
    ///   - port: The port.
    ///   - user: The user.
    ///   - key: Where the private key is.
    ///   - machineKeys: The path of the key on each server that has one, by its host id.
    ///   - fold: A name lowercased and folded to Latin as far as the machine can (``FlowSlug``).
    /// - Returns: The connection.
    /// - Throws: `ConnectionConfigError` with the reason.
    package static func ssh(
        name: String,
        host: String,
        port: Int = 22,
        user: String,
        key: SSHServer.Key,
        machineKeys: [String: String] = [:],
        folding fold: (String) -> String
    ) throws(ConnectionConfigError) -> Connection {
        let server = try SSHServer.checked(host: host, port: port, user: user, key: key, machineKeys: machineKeys)
        let slug = FlowSlug.make(fromFolded: fold(name), fallback: "server", reserved: [])
        return Connection(name: slug, kind: .ssh(server))
    }

    /// Makes a plain secret for scripts.
    ///
    /// - Parameter name: The secret's full name; outside folders it is its env name.
    /// - Returns: The connection.
    /// - Throws: `ConnectionConfigError` when it cannot be an env name.
    package static func secret(name: String) throws(ConnectionConfigError) -> Connection {
        guard ConnectionName.isValid(name, kind: .secret) else {
            throw ConnectionConfigError(
                message: "Couldn't add: this name cannot be an env name.",
                fix: "Use letters, digits and _."
            )
        }
        return Connection(name: name, kind: .secret)
    }

    private static func parseJSON(_ text: String) throws(ConnectionConfigError) -> JSONValue {
        do {
            return try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        } catch {
            throw ConnectionConfigError(
                message: "Not valid JSON: \(AutomationJSON.syntaxDetail(of: error))",
                fix: "Nothing is added until it parses."
            )
        }
    }

    /// Reads a server's JSON, refusing one that names a secret Drakkar keeps for itself.
    ///
    /// - Parameters:
    ///   - name: The connection's name.
    ///   - value: The server's JSON.
    ///   - refused: The secrets of ``ownSecrets`` it may not name.
    /// - Returns: The kind.
    /// - Throws: `ConnectionConfigError` with the reason.
    fileprivate static func serverKind(
        named name: String,
        _ value: JSONValue,
        refusing refused: Set<String> = Set(ownSecrets.keys)
    ) throws(ConnectionConfigError) -> ConnectionKind {
        let kind = try anyServerKind(named: name, value)
        let names = Connection(name: name, kind: kind).secretNames
        if let secret = names.first(where: refused.contains), let what = ownSecrets[secret] {
            throw ConnectionConfigError(
                message: "\(name): ${\(secret)} is the name Drakkar keeps \(what) under.",
                fix: "Give this secret another name."
            )
        }
        return kind
    }

    private static func anyServerKind(
        named name: String,
        _ value: JSONValue
    ) throws(ConnectionConfigError) -> ConnectionKind {
        let command = value["command"]
        let url = value["url"]
        guard command != nil || url != nil else {
            throw ConnectionConfigError(
                message: "\(name) has no \"command\" or \"url\".",
                fix: "Add one of them, as the server's README shows."
            )
        }
        guard command == nil || url == nil else {
            throw ConnectionConfigError(
                message: "\(name) has both \"command\" and \"url\".",
                fix: "Keep the one this server uses."
            )
        }
        if let type = value["type"]?.stringValue, !["stdio", "http", "streamable-http"].contains(type) {
            throw ConnectionConfigError(
                message: "\(name) has a server type Drakkar can't use.",
                fix: "Drakkar works with stdio and HTTP servers."
            )
        }
        if let url {
            return .mcpHTTP(
                MCPHTTPServer(
                    url: try serverURL(named: name, url),
                    headers: try stringMap(named: name, key: "headers", value["headers"])
                )
            )
        }
        guard let program = command?.stringValue, !program.isEmpty else {
            throw ConnectionConfigError(message: "\(name): \"command\" must be text.", fix: "Write the program to run.")
        }
        return .mcpStdio(
            MCPStdioServer(
                command: program,
                args: try stringList(named: name, value["args"]),
                env: try stringMap(named: name, key: "env", value["env"])
            )
        )
    }

    private static func serverURL(named name: String, _ value: JSONValue) throws(ConnectionConfigError) -> String {
        // A reference can be anywhere in the address, and `$` and braces would not parse as a URL.
        let text = value.stringValue ?? ""
        let names = SecretReference.names(in: text)
        let probe = SecretReference.substituting(
            in: text,
            values: Dictionary(uniqueKeysWithValues: names.map { ($0, "x") })
        )
        let parts = URLComponents(string: probe)
        guard let scheme = parts?.scheme?.lowercased(), ["http", "https"].contains(scheme),
            parts?.host?.isEmpty == false
        else {
            throw ConnectionConfigError(
                message: "\(name): \"url\" must be an http or https address.",
                fix: "Copy the address from the server's README."
            )
        }
        return text
    }

    private static func stringList(named name: String, _ value: JSONValue?) throws(ConnectionConfigError) -> [String] {
        guard let value, value != .null else { return [] }
        let problem = ConnectionConfigError(
            message: "\(name): \"args\" must be a list of text.",
            fix: "Put each argument in quotes."
        )
        guard case .array(let items) = value else { throw problem }
        var list: [String] = []
        for item in items {
            guard let text = item.stringValue else { throw problem }
            list.append(text)
        }
        return list
    }

    private static func stringMap(
        named name: String,
        key: String,
        _ value: JSONValue?
    ) throws(ConnectionConfigError) -> [String: String] {
        guard let value, value != .null else { return [:] }
        let problem = ConnectionConfigError(
            message: "\(name): \"\(key)\" must map names to text.",
            fix: "Put each value in quotes."
        )
        guard case .object(let object) = value else { throw problem }
        var map: [String: String] = [:]
        for (itemName, item) in object {
            guard let text = item.stringValue else { throw problem }
            map[itemName] = text
        }
        return map
    }

    fileprivate var serverValue: JSONValue? {
        func strings(_ map: [String: String]) -> JSONValue {
            .object(map.mapValues(JSONValue.string))
        }
        switch kind {
        case .mcpStdio(let server):
            var object: [String: JSONValue] = ["command": .string(server.command)]
            if !server.args.isEmpty { object["args"] = .array(server.args.map(JSONValue.string)) }
            if !server.env.isEmpty { object["env"] = strings(server.env) }
            return .object(object)
        case .mcpHTTP(let server):
            var object: [String: JSONValue] = ["url": .string(server.url)]
            if !server.headers.isEmpty { object["headers"] = strings(server.headers) }
            return .object(object)
        case .ssh, .secret:
            return nil
        }
    }
}

extension SSHServer {
    /// Makes a server, checking what ends up on the command line.
    ///
    /// A leading dash would read as an option, and some options run a command by themselves.
    ///
    /// - Parameters:
    ///   - host: The host.
    ///   - port: The port.
    ///   - user: The user.
    ///   - key: Where the private key is.
    ///   - machineKeys: The path of the key on each server that has one, by its host id.
    /// - Returns: The server.
    /// - Throws: `ConnectionConfigError` with the reason.
    package static func checked(
        host: String,
        port: Int,
        user: String,
        key: Key,
        machineKeys: [String: String]
    ) throws(ConnectionConfigError) -> SSHServer {
        func isCommandLineWord(_ text: String) -> Bool {
            !text.isEmpty && !text.hasPrefix("-") && !text.contains(where: \.isWhitespace)
        }
        guard isCommandLineWord(host) else {
            throw ConnectionConfigError(message: "This host can't be used.", fix: "Write a host name or an address.")
        }
        guard isCommandLineWord(user) else {
            throw ConnectionConfigError(message: "This user can't be used.", fix: "Write the user's login name.")
        }
        guard (1...65535).contains(port) else {
            throw ConnectionConfigError(message: "This port can't be used.", fix: "Use a number from 1 to 65535.")
        }
        if case .file(let path) = key, path.isEmpty || path.hasPrefix("-") {
            throw ConnectionConfigError(message: "This key file can't be used.", fix: "Choose a key file.")
        }
        // A server's path goes into its ssh's command line as the value of `-i`.
        guard machineKeys.values.allSatisfy(isKeyPath) else {
            throw ConnectionConfigError(
                message: "This key file can't be used.",
                fix: "Write its whole path there, from / or ~/."
            )
        }
        return SSHServer(host: host, port: port, user: user, key: key, machineKeys: machineKeys)
    }
}

extension Connection: Codable {
    /// The `kind` of a connection in a file.
    private enum FileKind: String, CaseIterable {
        case mcp, ssh, secret
    }

    /// The `kind` values of the connections this Drakkar reads from a file.
    package static let fileKinds = Set(FileKind.allCases.map(\.rawValue))

    /// Its `kind` in a file: `mcp`, `ssh` or `secret`.
    package var fileKind: String {
        switch kind {
        case .mcpStdio, .mcpHTTP: FileKind.mcp.rawValue
        case .ssh: FileKind.ssh.rawValue
        case .secret: FileKind.secret.rawValue
        }
    }

    private enum CodingKeys: String, CodingKey {
        case name, kind, server, host, port, user, environment
        case keyFile = "key_file"
        case machineKeys = "machine_keys"
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .name)
        do {
            switch FileKind(rawValue: try container.decode(String.self, forKey: .kind)) {
            case .mcp:
                let server = try container.decode(JSONValue.self, forKey: .server)
                // A file that named an SSH secret before they were Drakkar's own still reads, and keeps its Allow:
                // its values are refused only at start (`namedOwnSecret`).
                let kind = try Self.serverKind(named: name, server, refusing: [MCPSignIn.secretName])
                self = Connection(name: name, kind: kind)
                self.environment = Self.environment(in: container)
            case .ssh:
                let keyFile = try container.decodeIfPresent(String.self, forKey: .keyFile)
                let server = try SSHServer.checked(
                    host: try container.decode(String.self, forKey: .host),
                    port: try container.decodeIfPresent(Int.self, forKey: .port) ?? 22,
                    user: try container.decode(String.self, forKey: .user),
                    key: keyFile.map(SSHServer.Key.file) ?? .stored,
                    machineKeys: try container.decodeIfPresent([String: String].self, forKey: .machineKeys) ?? [:]
                )
                self = Connection(name: name, kind: .ssh(server))
                self.environment = Self.environment(in: container)
            case .secret:
                self = try Self.secret(name: name)
            case nil:
                throw DecodingError.dataCorruptedError(
                    forKey: .kind,
                    in: container,
                    debugDescription: "must be one of: mcp, ssh, secret"
                )
            }
        } catch let error as ConnectionConfigError {
            throw DecodingError.dataCorruptedError(forKey: .name, in: container, debugDescription: ErrorText.of(error))
        }
    }

    /// The environment a file gives, none when it gives none or one this Drakkar does not know.
    private static func environment(in container: KeyedDecodingContainer<CodingKeys>) -> ServerEnvironment? {
        ServerEnvironment(word: try? container.decodeIfPresent(String.self, forKey: .environment))
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(environment?.rawValue, forKey: .environment)
        try container.encode(fileKind, forKey: .kind)
        switch kind {
        case .mcpStdio, .mcpHTTP:
            try container.encodeIfPresent(serverValue, forKey: .server)
        case .ssh(let server):
            try container.encode(server.host, forKey: .host)
            try container.encode(server.port, forKey: .port)
            try container.encode(server.user, forKey: .user)
            if case .file(let path) = server.key { try container.encode(path, forKey: .keyFile) }
            if !server.machineKeys.isEmpty { try container.encode(server.machineKeys, forKey: .machineKeys) }
        case .secret:
            break
        }
    }
}
