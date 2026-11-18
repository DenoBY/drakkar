#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The connections an agent calls, as Drakkar's MCP server lists them in its instructions: names and kinds only.
///
/// No host, user or port: an address would tempt the agent into a direct `ssh`, which has no key.
package enum ConnectionCatalog {
    /// A connection bound to the agent's project or to Scratch.
    package struct Entry: Sendable, Hashable {
        /// The name `connection_call` takes; for a plain secret, the variable it is in.
        package var name: String
        package var kind: Kind

        package init(name: String, kind: Kind) {
            self.name = name
            self.kind = kind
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

    /// The lines of the catalog: a head and a row each; none for no connections.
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
        return [head] + entries.map { "- \($0.name) (\(words(of: $0.kind)))" }
    }

    private static func words(of kind: Kind) -> String {
        switch kind {
        case .mcp: "MCP"
        case .ssh: "SSH"
        case .secret: "secret, in your environment"
        }
    }

    /// The catalog's entry of a connection a machine keeps; `nil` for a definition of no kind it knows.
    package static func entry(of connection: SyncedConnection) -> Entry? {
        guard let kind = connection.definition["kind"]?.stringValue.flatMap(Kind.init(rawValue:)) else { return nil }
        return Entry(name: name(connection.name, kind: kind), kind: kind)
    }

    /// The name the agent uses: a plain secret by its variable, anything else by the name `connection_call` takes.
    package static func name(_ connection: String, kind: Kind) -> String {
        kind == .secret ? ConnectionEnv.variable(of: connection) : connection
    }
}
