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
    /// The agents on the machine the connection goes to.
    ///
    /// The roots there of the projects it or its folder is bound to; bound to no project, it goes only to Scratch
    /// and to the automations that turn it on. Scratch gets every one.
    package var binding: ConnectionBinding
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
        binding: ConnectionBinding = .none,
        keyPath: String? = nil,
        machine: String? = nil,
        knownHosts: [String]? = nil
    ) {
        self.name = name
        self.definition = definition
        self.binding = binding
        self.keyPath = keyPath
        self.machine = machine
        self.knownHosts = knownHosts
    }

    private enum CodingKeys: String, CodingKey {
        case name, definition, keyPath, machine, knownHosts
        case binding = "boundTo"
        /// The one project of a copy from before connections were bound to several projects.
        case project
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        definition = try container.decode(JSONValue.self, forKey: .definition)
        if let binding = try container.decodeIfPresent(ConnectionBinding.self, forKey: .binding) {
            self.binding = binding
        } else {
            let project = try container.decodeIfPresent(String.self, forKey: .project)
            binding = ConnectionBinding(projects: [project].compactMap(\.self))
        }
        keyPath = try container.decodeIfPresent(String.self, forKey: .keyPath)
        machine = try container.decodeIfPresent(String.self, forKey: .machine)
        knownHosts = try container.decodeIfPresent([String].self, forKey: .knownHosts)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(definition, forKey: .definition)
        try container.encode(binding, forKey: .binding)
        try container.encodeIfPresent(keyPath, forKey: .keyPath)
        try container.encodeIfPresent(machine, forKey: .machine)
        try container.encodeIfPresent(knownHosts, forKey: .knownHosts)
    }

    /// Returns a root as a machine compares the roots of bindings: two spellings of one folder alike.
    package static func rootKey(_ root: String) -> String? {
        root.isEmpty ? nil : PathKey.normalized(URL(filePath: root, directoryHint: .isDirectory))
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
