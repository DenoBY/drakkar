#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The plain secrets an agent or an automation starts with in its environment, each under its own short name.
///
/// Two secrets of one name that reach the same agent clash: it gets neither, rather than one it might take for the
/// other, and Settings shows the clash at both. Scratch gets every secret but those whose variable would change how
/// its agent signs in, works or reaches the network: one project's own API key would move every Scratch session onto
/// it.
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

    /// Returns whether Scratch's agent gets a secret in `variable`: not one any agent's program keeps for itself
    /// (``AgentKind/ownsVariable(_:)``).
    package static func reachesScratch(_ variable: String) -> Bool {
        owner(of: variable) == nil
    }

    /// The agent whose program keeps `variable` for itself, `nil` when none does.
    package static func owner(of variable: String) -> AgentKind? {
        AgentKind.agents.first { $0.ownsVariable(variable) }
    }

    /// Picks the secrets the agents of `target` get, each variable once: a project's, those bound to it; Scratch's,
    /// every one ``reachesScratch(_:)`` lets in.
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
        let taken = secrets.filter { secret in
            switch target {
            case .scratch: reachesScratch(secret.variable)
            case .project: secret.binding.includes(target, by: key)
            }
        }
        return pick(names: taken.map(\.connection))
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
