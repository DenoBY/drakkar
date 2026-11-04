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

    /// How it waits for Allow, `nil` when it does not.
    package var change: Change? {
        switch (current, allowed) {
        case (nil, _): .removed
        case (_, nil): .added
        case (let current, let allowed): current == allowed ? nil : .changed
        }
    }
}

/// Everything the page shows about connections.
package struct ConnectionsSnapshot: Sendable, Hashable {
    /// Every connection of either file, by name.
    package var entries: [ConnectionEntry]
    /// Why `connections.json` cannot be read; the entries then show the last allowed config, which keeps working.
    package var fileProblem: ConnectionConfigError?

    package init(entries: [ConnectionEntry] = [], fileProblem: ConnectionConfigError? = nil) {
        self.entries = entries
        self.fileProblem = fileProblem
    }

    /// The entry named `name`.
    package func entry(named name: String) -> ConnectionEntry? {
        entries.first { $0.name == name }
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
