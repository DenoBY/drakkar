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

    package init(name: String, definition: JSONValue, project: String? = nil) {
        self.name = name
        self.definition = definition
        self.project = project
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
