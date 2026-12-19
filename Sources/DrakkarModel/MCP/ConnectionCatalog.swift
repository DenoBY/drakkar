#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The connections an agent calls, as Drakkar's MCP server lists them in its instructions: names and kinds only.
///
/// No host, user or port: an address would tempt the agent into a direct `ssh`, which has no key.
package enum ConnectionCatalog {
    /// A connection the agent has: one bound to its project, any for Scratch.
    package struct Entry: Sendable, Hashable {
        /// The name `connection_call` takes; for a plain secret, the variable it is in.
        package var name: String
        package var kind: Kind
        /// The environment of its server, `nil` for none.
        package var environment: ServerEnvironment?

        package init(name: String, kind: Kind, environment: ServerEnvironment? = nil) {
            self.name = name
            self.kind = kind
            self.environment = kind == .secret ? nil : environment
        }
    }

    /// What a connection is, as the catalog says it.
    package enum Kind: String, Sendable, Hashable {
        case mcp
        case ssh
        case secret
    }

    /// Whose connections they are.
    package enum Owner: Sendable, Hashable {
        case project
        case scratch
    }

    /// Returns whether the agents of `target` have `entry`: Scratch's lack a plain secret that would change how they
    /// sign in, work or reach the network (``ConnectionEnv/reachesScratch(_:)``).
    package static func isHeld(_ entry: Entry, by target: ConnectionTarget) -> Bool {
        entry.kind != .secret || target != .scratch || ConnectionEnv.reachesScratch(entry.name)
    }

    /// The line under a catalog that lists a production connection.
    package static let productionLine =
        "Production connections: read and inspect only; change anything there only when the user asks for it."

    /// The lines of the catalog: a head and a row each, `name (SSH, production)`, then the line on production when
    /// one is there; none for no connections.
    ///
    /// - Parameters:
    ///   - entries: The connections, in the order of the user's list.
    ///   - owner: The project or Scratch.
    /// - Returns: The lines.
    package static func lines(of entries: [Entry], of owner: Owner) -> [String] {
        guard !entries.isEmpty else { return [] }
        let whose = owner == .project ? "this project" : "Scratch"
        let head =
            "Connections of \(whose). Reach them only with \(AutomationMCPTools.connectionCall); you have no keys for "
            + "direct ssh. The list may be outdated: \(AutomationMCPTools.connectionList) has the current one."
        let rows = entries.map { entry in
            let facts = [words(of: entry.kind)] + (entry.environment.map { [$0.rawValue] } ?? [])
            return "- \(entry.name) (\(facts.joined(separator: ", ")))"
        }
        let production = entries.contains { $0.environment == .production } ? ["", productionLine] : []
        return [head] + rows + production
    }

    private static func words(of kind: Kind) -> String {
        switch kind {
        case .mcp: "MCP"
        case .ssh: "SSH"
        case .secret: "secret, in your environment"
        }
    }

    /// The catalog's entry of a connection a machine keeps; `nil` for one this Drakkar does not read.
    package static func entry(of connection: SyncedConnection) -> Entry? {
        (try? Connection(synced: connection)).map(entry(of:))
    }

    /// The catalog's entry of `connection`.
    package static func entry(of connection: Connection) -> Entry {
        let kind: Kind =
            switch connection.kind {
            case .ssh: .ssh
            case .mcpStdio, .mcpHTTP: .mcp
            case .secret: .secret
            }
        return Entry(name: name(connection.name, kind: kind), kind: kind, environment: connection.environment)
    }

    /// The name the agent uses: a plain secret by its variable, anything else by the name `connection_call` takes.
    package static func name(_ connection: String, kind: Kind) -> String {
        kind == .secret ? ConnectionEnv.variable(of: connection) : connection
    }
}

extension ConnectionsSnapshot {
    /// The allowed connections the agents of `target` have, in the list's order, for their instructions.
    package func catalog(for target: ConnectionTarget) -> [ConnectionCatalog.Entry] {
        listed.compactMap { entry -> ConnectionCatalog.Entry? in
            guard let connection = entry.allowed, reaches(entry.name, as: .agent(target)) else { return nil }
            return ConnectionCatalog.entry(of: connection)
        }
        .filter { ConnectionCatalog.isHeld($0, by: target) }
    }
}
