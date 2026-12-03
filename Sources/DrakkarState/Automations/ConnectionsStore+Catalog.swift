import DrakkarCore
import DrakkarModel

extension ConnectionsStore {
    /// The connections the agents of `target` have, as Drakkar's MCP server lists them for its agent: what it calls
    /// and the plain secrets in its environment, in the order of the user's list.
    package func catalog(for target: ConnectionTarget) -> [ConnectionCatalog.Entry] {
        snapshot.listed.compactMap { entry -> ConnectionCatalog.Entry? in
            guard let connection = entry.allowed, snapshot.reaches(entry.name, as: .agent(target)) else { return nil }
            let kind: ConnectionCatalog.Kind =
                switch connection.kind {
                case .ssh: .ssh
                case .mcpStdio, .mcpHTTP: .mcp
                case .secret: .secret
                }
            return ConnectionCatalog.Entry(
                name: ConnectionCatalog.name(entry.name, kind: kind),
                kind: kind,
                environment: connection.environment
            )
        }
        .filter { ConnectionCatalog.isHeld($0, by: target) }
    }

    /// The connections of the project at `root` for its agents.
    package func catalog(ofProjectAt root: String) -> [ConnectionCatalog.Entry] {
        catalog(for: .project(ConnectionReach.key(root) ?? ""))
    }
}
