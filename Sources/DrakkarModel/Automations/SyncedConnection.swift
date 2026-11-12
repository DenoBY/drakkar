#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A connection the Mac allowed, as a machine that syncs connections keeps its copy: the Mac is the source.
///
/// The definition is the connection as the Mac's file of allowed connections writes it, `${NAME}` in place of each
/// secret; the values go apart (``SecretKey``).
package struct SyncedConnection: Codable, Hashable, Sendable {
    /// The connection's full name, its folder in it.
    package var name: String
    /// The connection as the Mac's file writes it.
    package var definition: JSONValue
    /// The root, on the machine, of the project the connection's folder is bound to; `nil` for every project.
    package var project: String?
    /// The path, on the machine, of the key of an SSH connection that reaches its host from there; `nil` when the
    /// machine has none, and then nothing there reaches it.
    package var keyPath: String?
    /// The machine's name as the Mac shows it, which the reason of a run refused for want of a key names.
    package var machine: String?
    /// The lines of `known_hosts` the user confirmed on the Mac for an SSH connection's host: public, and what makes
    /// the machine's `ssh` trust only that host.
    package var knownHosts: [String]?

    package init(
        name: String,
        definition: JSONValue,
        project: String? = nil,
        keyPath: String? = nil,
        machine: String? = nil,
        knownHosts: [String]? = nil
    ) {
        self.name = name
        self.definition = definition
        self.project = project
        self.keyPath = keyPath
        self.machine = machine
        self.knownHosts = knownHosts
    }

    /// The fields of a definition that only the Mac reads: the Mac's key file and each machine's key path.
    package static let macOnlyFields = ["key_file", "machine_keys"]

    /// True for an SSH connection.
    package var isSSH: Bool {
        definition["kind"]?.stringValue == "ssh"
    }

    /// This connection as the machine `host` gets it: the path of its own key there and nothing of the Mac's key or of
    /// another machine's.
    ///
    /// - Parameters:
    ///   - host: The machine's host id.
    ///   - name: The machine's name as the Mac shows it.
    /// - Returns: The connection to send there.
    package func forMachine(_ host: String, named name: String) -> SyncedConnection {
        guard isSSH, case .object(var fields) = definition else { return self }
        let path = fields["machine_keys"]?[host]?.stringValue
        for field in Self.macOnlyFields { fields[field] = nil }
        var sent = self
        sent.definition = .object(fields)
        sent.keyPath = path
        sent.machine = name
        return sent
    }

    /// Whether `name` can be a connection's name on a machine: letters, digits, `-` and `_` in parts joined by dots,
    /// so it names a folder of its own and nothing above it.
    package static func isValidName(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return name.utf8.count <= 255 && !parts.isEmpty
            && parts.allSatisfy { part in
                !part.isEmpty
                    && part.unicodeScalars.allSatisfy { scalar in
                        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
                            || scalar == "-" || scalar == "_"
                    }
            }
    }
}

/// A secret of a connection: the connection's full name and the secret's name, as `${NAME}` refers to it.
package struct SecretKey: Codable, Hashable, Sendable, Comparable {
    package var connection: String
    package var name: String

    package init(connection: String, name: String) {
        self.connection = connection
        self.name = name
    }

    package static func < (lhs: SecretKey, rhs: SecretKey) -> Bool {
        (lhs.connection, lhs.name) < (rhs.connection, rhs.name)
    }

    /// True for a key a machine keeps a file for: a valid connection name and secret name.
    package var isValid: Bool {
        SyncedConnection.isValidName(connection) && SecretReference.isValidName(name)
    }
}
