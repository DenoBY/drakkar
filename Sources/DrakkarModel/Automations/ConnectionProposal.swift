#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why `connection_save` refused; it names keys and places, never a value it was given.
package struct ConnectionProposalError: Error, Sendable, Hashable {
    package var message: String

    package init(_ message: String) {
        self.message = message
    }
}

/// Reads the arguments of `connection_save`: what an agent proposes, with no secret's value in it.
///
/// Nothing tells a token from a setting for certain, so `env` and `headers` take only `${NAME}`, as Import moves
/// everything else out of them, and `args` and the URL are refused where they read as holding a secret. What gets past
/// this is still only a proposal: the yellow block shows it all before anything runs.
package enum ConnectionProposal {
    private static let keys: Set<String> = ["name", "kind", "server", "host", "port", "user", "key_file"]
    private static let setTheValue =
        "A secret's value never goes through you, the agent: write ${NAME} in its place and ask the user to set the "
        + "value in Settings › Connections."
    /// The longest word before a reference, as in `Bearer ${KEY}`.
    private static let schemeLimit = 16
    /// The shortest word that reads as a token by its look alone.
    private static let tokenLength = 20

    /// Reads the arguments.
    ///
    /// - Parameters:
    ///   - arguments: The `arguments` object as the agent sent it.
    ///   - fold: A name lowercased and folded to Latin as far as the machine can (``FlowSlug``).
    /// - Returns: The connection, with `${NAME}` for secrets.
    /// - Throws: `ConnectionProposalError`.
    package static func parse(
        _ arguments: [String: JSONValue],
        folding fold: (String) -> String
    ) throws(ConnectionProposalError) -> Connection {
        if let unknown = arguments.keys.sorted().first(where: { !keys.contains($0) }) {
            throw ConnectionProposalError("`\(unknown)` isn't a field of connection_save. \(setTheValue)")
        }
        guard let name = arguments["name"]?.stringValue, !name.isEmpty else {
            throw ConnectionProposalError("`name` is required.")
        }
        let connection: Connection
        do throws(ConnectionConfigError) {
            connection = try self.connection(named: name, arguments, folding: fold)
        } catch {
            throw ConnectionProposalError(ErrorText.of(error))
        }
        if let place = placeHoldingValue(in: connection) {
            throw ConnectionProposalError("\(place) of \(name) reads as holding a value. \(setTheValue)")
        }
        return connection
    }

    private static func connection(
        named name: String,
        _ arguments: [String: JSONValue],
        folding fold: (String) -> String
    ) throws(ConnectionConfigError) -> Connection {
        switch arguments["kind"]?.stringValue {
        case "mcp":
            let server = arguments["server"] ?? [:]
            let text = (try? JSONEncoder().encode(server)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "{}"
            return try Connection.parseMCPServer(name: name, text)
        case "ssh":
            let port = arguments["port"]?.intValue ?? 22
            let key = arguments["key_file"]?.stringValue.map(SSHServer.Key.file) ?? .stored
            let host = arguments["host"]?.stringValue ?? ""
            let user = arguments["user"]?.stringValue ?? ""
            let server = try Connection.ssh(name: name, host: host, port: port, user: user, key: key, folding: fold)
            return Connection(name: name, kind: server.kind)
        case "secret":
            return try Connection.secret(name: name)
        default:
            throw ConnectionConfigError(message: "`kind` is required.", fix: "It is one of mcp, ssh, secret.")
        }
    }

    /// The place in the settings that reads as holding a value, in words, without the value.
    private static func placeHoldingValue(in connection: Connection) -> String? {
        switch connection.kind {
        case .mcpStdio(let server):
            if let key = server.env.keys.sorted().first(where: { holdsValue(server.env[$0] ?? "") }) {
                return "`env` \(key)"
            }
            return argumentHoldingValue(in: server.args).map { "`args` item \($0 + 1)" }
        case .mcpHTTP(let server):
            if let key = server.headers.keys.sorted().first(where: { holdsValue(server.headers[$0] ?? "") }) {
                return "`headers` \(key)"
            }
            return urlHoldsValue(server.url) ? "`url`" : nil
        case .ssh, .secret:
            return nil
        }
    }

    /// True when a value of `env` or `headers` holds more than a reference and the word of a scheme before it.
    private static func holdsValue(_ text: String) -> Bool {
        if text.isEmpty { return false }
        let names = SecretReference.names(in: text)
        guard !names.isEmpty else { return true }
        let holes = Dictionary(uniqueKeysWithValues: names.map { ($0, "") })
        let rest = SecretReference.substituting(in: text, values: holes).trimming(.whitespaces)
        return rest.count > schemeLimit || !rest.allSatisfy { $0.isASCII && $0.isLetter }
    }

    /// The index of the first argument that reads as holding a value: after a flag's name, or by its look.
    private static func argumentHoldingValue(in args: [String]) -> Int? {
        for (index, argument) in args.enumerated() {
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2, argument.hasPrefix("-"), namesSecret(parts[0]), isPlain(parts[1]) { return index }
            if isPlain(argument), looksLikeToken(parts.last ?? argument) { return index }
            let next = args.indices.contains(index + 1) ? args[index + 1] : nil
            if argument.hasPrefix("-"), parts.count == 1, namesSecret(argument), let next, !next.hasPrefix("-"),
                isPlain(next)
            {
                return index + 1
            }
        }
        return nil
    }

    /// True when the URL has a password, a query value named as a secret, or a part that looks like a token.
    private static func urlHoldsValue(_ url: String) -> Bool {
        let afterScheme = url.split(separator: "://", maxSplits: 1).last.map(String.init) ?? url
        let parts = afterScheme.split(separator: "?", maxSplits: 1).map(String.init)
        let address = parts.first ?? ""
        let authority = address.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        if authority.contains("@"), isPlain(authority) { return true }
        if address.split(separator: "/").contains(where: { isPlain(String($0)) && looksLikeToken(String($0)) }) {
            return true
        }
        guard parts.count == 2 else { return false }
        return parts[1].split(separator: "&").contains { item in
            let pair = item.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2, isPlain(pair[1]) else { return false }
            return namesSecret(pair[0]) || looksLikeToken(pair[1])
        }
    }

    private static func isPlain(_ text: String) -> Bool {
        SecretReference.names(in: text).isEmpty
    }

    private static func namesSecret(_ flag: String) -> Bool {
        let name = flag.drop { $0 == "-" }.replacing("-", with: "_").uppercased()
        return name == "KEY" || name == "AUTH" || SecretVariableName.matches(name)
    }

    /// True for a long word of letters and digits with no path or version in it.
    private static func looksLikeToken(_ word: String) -> Bool {
        guard word.count >= tokenLength else { return false }
        let isWord = word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_+=".contains($0)) }
        return isWord && word.contains(where: \.isLetter) && word.contains(where: \.isNumber)
    }
}
