import DrakkarModel
import Foundation

/// One connection as the two files see it.
package struct ConnectionEntry: Sendable, Hashable {
    /// How the file differs from what was last allowed.
    package enum Change: Sendable, Hashable {
        case added
        case changed
        case removed
    }

    package var name: String
    /// What `connections.json` holds, `nil` when an edit took it out.
    package var current: Connection?
    /// What runs: the last allowed version, `nil` when there is none.
    package var allowed: Connection?

    package init(name: String, current: Connection?, allowed: Connection?) {
        self.name = name
        self.current = current
        self.allowed = allowed
    }

    /// The version the page shows: what the file holds, or what was allowed when an edit took it out.
    package var shown: Connection? {
        current ?? allowed
    }

    /// How it waits for Allow, `nil` when it does not.
    package var change: Change? {
        switch (current, allowed) {
        case (nil, _): .removed
        case (_, nil): .added
        case (let current, let allowed): current == allowed ? nil : .changed
        }
    }
}

/// A connection of the files that this Drakkar leaves out, such as one of a kind a newer Drakkar added; the files keep
/// it as it is.
package struct SkippedConnection: Sendable, Hashable {
    /// Its name as the file has it, `nil` for none.
    package var name: String?
    /// The kind this Drakkar does not know.
    package var kind: String

    package init(name: String?, kind: String) {
        self.name = name
        self.kind = kind
    }

    /// What the page says of it.
    package var sentence: String {
        "\(name ?? "A connection") is skipped: unknown kind “\(kind)”, likely from a newer Drakkar. It stays in the file."
    }
}

/// Everything the page shows about connections.
package struct ConnectionsSnapshot: Sendable, Hashable {
    /// Every connection of either file, by name.
    package var entries: [ConnectionEntry]
    /// Why `connections.json` cannot be read; the entries then show the last allowed config, which keeps working.
    package var fileProblem: ConnectionConfigError?
    /// When `connections.json` last changed, for saying so beside what waits for Allow.
    package var fileChanged: Date?
    /// The folders the user files connections in, empty ones too, in the order they were made, each with its
    /// connections in the list's order.
    package var folders: [ConnectionFolder]
    /// The top level of the list as the user ordered it, connections outside folders and folders mixed.
    package var order: [ConnectionListItem]
    /// Who the user bound folders and connections to, as the copy of what the user allowed keeps it.
    package var bindings: ConnectionBindings
    /// The connections of either file this Drakkar leaves out, by name.
    package var skipped: [SkippedConnection]

    package init(
        entries: [ConnectionEntry] = [],
        fileProblem: ConnectionConfigError? = nil,
        fileChanged: Date? = nil,
        folders: [ConnectionFolder] = [],
        order: [ConnectionListItem] = [],
        bindings: ConnectionBindings = ConnectionBindings(),
        skipped: [SkippedConnection] = []
    ) {
        self.entries = entries
        self.fileProblem = fileProblem
        self.fileChanged = fileChanged
        self.folders = folders
        self.order = order
        self.bindings = bindings
        self.skipped = skipped
    }

    /// The list's order, holding every entry: one the order does not name yet comes last.
    package var layout: ConnectionLayout {
        ConnectionLayout.resolved(order: order, folders: folders, connections: entries.compactMap(\.shown))
    }

    /// The entries in the list's order, every folder open.
    package var listed: [ConnectionEntry] {
        layout.connectionNames.compactMap(entry(named:))
    }

    /// The entry named `name`.
    package func entry(named name: String) -> ConnectionEntry? {
        entries.first { $0.name == name }
    }

    /// The name of the folder that holds the connection `name`, `nil` for one outside folders.
    package func folder(of name: String) -> String? {
        folders.first { $0.connections.contains(name) }?.name
    }

    /// The names of the folders, for reading a tool's name (``AutomationToolName/init(_:folders:)``).
    package var folderNames: Set<String> {
        Set(folders.map(\.name))
    }

    /// The connections the page shows, each once.
    package var shownConnections: [Connection] {
        entries.compactMap(\.shown)
    }
}

/// A folder of Settings › Connections: a name and the connections filed in it, by full name.
///
/// The folder is part of the name of each connection in it (``ConnectionName``); `connections.json` keeps the folders
/// beside the connections for the order inside each and for the empty ones.
package struct ConnectionFolder: Sendable, Hashable, Codable {
    package var name: String
    package var connections: [String]
    package init(name: String, connections: [String] = []) {
        self.name = name
        self.connections = connections
    }

    /// Returns the name a folder takes for what was typed, `nil` for one that is blank.
    package static func cleanName(_ name: String) -> String? {
        ConnectionName.folderName(from: name)
    }

    /// Whether `name` is the name of a folder in `folders` other than `renaming`, whatever its case.
    package static func isTaken(_ name: String, in folders: [ConnectionFolder], renaming: String? = nil) -> Bool {
        folders.contains { $0.name != renaming && $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Returns the folders as a hand-edited file may give them, made consistent.
    ///
    /// Blank names go, a name taken earlier goes with its connections, and a connection filed twice stays in the
    /// first folder only.
    ///
    /// - Parameter folders: The folders as read.
    /// - Returns: The folders to show and keep.
    package static func normalized(_ folders: [ConnectionFolder]) -> [ConnectionFolder] {
        var kept: [ConnectionFolder] = []
        var filed = Set<String>()
        for folder in folders {
            let name = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !isTaken(name, in: kept) else { continue }
            let connections = folder.connections.filter { filed.insert($0).inserted }
            kept.append(ConnectionFolder(name: name, connections: connections))
        }
        return kept
    }

    /// Returns the folders as the connections' names have them: each connection in the folder its name starts with.
    ///
    /// A connection the folders kept goes where they keep it, one they don't keep goes to the end of its folder, and
    /// a folder that only a name names comes last; a connection kept in a folder its name doesn't start with goes, and
    /// so does a folder named like a connection outside folders.
    ///
    /// - Parameters:
    ///   - folders: The folders as kept.
    ///   - connections: The connections.
    /// - Returns: The folders.
    package static func derived(_ folders: [ConnectionFolder], connections: [Connection]) -> [ConnectionFolder] {
        // A folder named like a connection outside folders would take that connection's tools.
        let top = Set(connections.filter { $0.folder == nil }.map { $0.name.lowercased() })
        var result = normalized(folders).filter { !top.contains($0.name.lowercased()) }.map { folder in
            ConnectionFolder(
                name: folder.name,
                connections: folder.connections.filter { ConnectionName.folder(of: $0) == folder.name }
            )
        }
        var filed = Set(result.flatMap(\.connections))
        for connection in connections {
            guard let folder = connection.folder, filed.insert(connection.name).inserted else { continue }
            if let index = result.firstIndex(where: { $0.name == folder }) {
                result[index].connections.append(connection.name)
            } else {
                result.append(ConnectionFolder(name: folder, connections: [connection.name]))
            }
        }
        return result
    }
}

/// What a form's save left behind.
package enum ConnectionSaveResult: Sendable, Hashable {
    /// It runs from now on.
    case allowed
    /// The file had changed outside the form or was already waiting, so the save waits for Allow too.
    case waitsForAllow
}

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

/// A server from another program's settings, in the form Drakkar keeps it.
///
/// Its settings hold `${NAME}`, and the values that were written in place wait in ``secrets`` until the user
/// imports it. It prints and reflects nothing but the name.
package struct ImportedConnection: Sendable, Hashable {
    package let connection: Connection
    package let secrets: ConnectionSecretSet

    package init(connection: Connection, secrets: ConnectionSecretSet) {
        self.connection = connection
        self.secrets = secrets
    }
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

        package init(name: String, reason: String) {
            self.name = name
            self.reason = reason
        }
    }

    package var connections: [ImportedConnection]
    package var skipped: [Skipped]

    package init(connections: [ImportedConnection] = [], skipped: [Skipped] = []) {
        self.connections = connections
        self.skipped = skipped
    }
}

/// A host's public key, as a user confirms it.
package struct SSHHostKey: Sendable, Hashable {
    /// The line `known_hosts` holds.
    package var line: String
    /// What the user compares, such as `SHA256:…`.
    package var fingerprint: String

    package init(line: String, fingerprint: String) {
        self.line = line
        self.fingerprint = fingerprint
    }
}

extension SSHHostKey {
    /// The key's type as the user reads it, such as `ED25519`.
    package var typeName: String {
        let words = line.split(separator: " ")
        guard words.count > 1 else { return "" }
        let type = words[1]
        if type.hasPrefix("ecdsa") { return "ECDSA" }
        return type.replacing("ssh-", with: "").uppercased()
    }
}

/// Where an SSH host stands before a sign-in.
package enum SSHHostState: Sendable, Hashable {
    /// The host showed no key.
    case unreachable
    /// The host did not answer within the time limit.
    case timedOut
    /// Nobody trusted a key of this host yet; it shows `key`.
    case unconfirmed(key: SSHHostKey)
    /// The user trusted a key of this host, which `ssh` checks as it signs in.
    case confirmed
}

/// What the user is asked about an SSH host: trust the key it shows?
package struct SSHHostQuestion: Sendable, Hashable {
    package var server: SSHServer
    package var key: SSHHostKey
    /// The fingerprint trusted before when the key changed, `nil` on a first connection.
    package var was: String?

    package init(server: SSHServer, key: SSHHostKey, was: String? = nil) {
        self.server = server
        self.key = key
        self.was = was
    }
}

/// A private key in the user's `~/.ssh`.
package struct SSHKeyFile: Sendable, Hashable {
    /// Its path under `~/.ssh`, such as `clients/acme/deploy_ed25519`.
    package var relativePath: String
    /// Whether it asks for a passphrase.
    package var isEncrypted: Bool

    package init(relativePath: String, isEncrypted: Bool) {
        self.relativePath = relativePath
        self.isEncrypted = isEncrypted
    }

    /// The path a connection keeps, from the home folder.
    package var path: String {
        "~/.ssh/\(relativePath)"
    }
}

/// Where the user's test of a connection stands, while its card or Add connection shows it.
package enum ConnectionTestState: Sendable, Hashable {
    case running
    case passed(ConnectionTestPass)
    case failed(ConnectionFailure)
}

/// What a test that went through found.
package enum ConnectionTestPass: Sendable, Hashable {
    /// An SSH host let the key in, in this many seconds.
    case connected(seconds: Double)
    /// MCP servers started and listed this many tools.
    case started(tools: Int)
    /// An HTTP MCP server in Add connection asked for a sign-in, which comes once it is added.
    case needsSignIn

    /// The line beside the link: `Connected · 0.4 s`, `Started · 14 tools`.
    package var words: String {
        switch self {
        case .connected(let seconds): "Connected · \(Self.seconds(seconds)) s"
        case .started(let tools): "Started · \(tools) tool\(tools == 1 ? "" : "s")"
        case .needsSignIn: "Needs sign-in — sign in after adding"
        }
    }

    /// `0.4`: seconds to a tenth.
    package static func seconds(_ seconds: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), max(seconds, 0.1))
    }
}

/// How talking to a connection's MCP server went.
package enum MCPServerStatus: Sendable, Hashable {
    case connecting
    /// `initialize` and `tools/list` worked.
    case connected(tools: [MCPTool])
    /// The reason, in words for the user, with secret values hidden.
    case failed(reason: String)
    /// An HTTP server answered 401: it wants a login or a key.
    case needsSignIn
}
