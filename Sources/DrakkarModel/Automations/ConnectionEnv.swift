#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The plain secrets an agent or an automation starts with in its environment, each under its own short name.
///
/// Two secrets of one name that reach the same agent clash: it gets neither, rather than one it might take for the
/// other, and Settings shows the clash at both.
package enum ConnectionEnv {
    /// A plain secret that may go into an environment.
    package struct Secret: Sendable, Hashable {
        /// The connection's full name, such as `primrose.DB_PASSWORD`.
        package var connection: String
        package var binding: ConnectionBinding

        package init(connection: String, binding: ConnectionBinding) {
            self.connection = connection
            self.binding = binding
        }

        /// The variable it goes in: its name within its folder, `DB_PASSWORD` of `primrose.DB_PASSWORD`.
        package var variable: String { ConnectionEnv.variable(of: connection) }
    }

    /// What one agent gets.
    package struct Pick: Sendable, Hashable {
        /// The connection of each variable it gets.
        package var connections: [String: String]
        /// The variables it gets none of, each with the connections that clash over it.
        package var clashes: [String: [String]]

        package init(connections: [String: String] = [:], clashes: [String: [String]] = [:]) {
            self.connections = connections
            self.clashes = clashes
        }
    }

    /// The variable a plain secret goes in: its name within its folder.
    package static func variable(of connection: String) -> String {
        connection.firstIndex(of: ".").map { String(connection[connection.index(after: $0)...]) } ?? connection
    }

    /// Picks the secrets the agents of `target` get: those bound to it, each variable once.
    ///
    /// - Parameters:
    ///   - secrets: The plain secrets with their bindings, their folders' in them.
    ///   - target: The project, by root, or Scratch.
    ///   - key: Writes a root the way two spellings of one folder compare equal.
    /// - Returns: What the agents get and what clashes.
    package static func pick(
        _ secrets: [Secret],
        for target: ConnectionTarget,
        by key: (String) -> String?
    ) -> Pick {
        pick(names: secrets.filter { $0.binding.includes(target, by: key) }.map(\.connection))
    }

    /// Picks from the secrets `names` turns on, as an automation's tools do: each variable once.
    package static func pick(names: [String]) -> Pick {
        var byVariable: [String: [String]] = [:]
        for name in names where byVariable[variable(of: name)]?.contains(name) != true {
            byVariable[variable(of: name), default: []].append(name)
        }
        var pick = Pick()
        for (variable, connections) in byVariable {
            if connections.count == 1 {
                pick.connections[variable] = connections[0]
            } else {
                pick.clashes[variable] = connections.sorted()
            }
        }
        return pick
    }
}
