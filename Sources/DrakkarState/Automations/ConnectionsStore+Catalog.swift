import DrakkarCore
import DrakkarModel

extension ConnectionsStore {
    /// The connections bound to `target`, as Drakkar's MCP server lists them for its agent: what it calls, the
    /// `for_you` ones of `connection_list`, in the order of the user's list.
    package func catalog(for target: ConnectionTarget) -> [ConnectionCatalog.Entry] {
        snapshot.listed.compactMap { entry in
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
    }

    /// The connections of the project at `root` for its agents.
    package func catalog(ofProjectAt root: String) -> [ConnectionCatalog.Entry] {
        catalog(for: .project(ConnectionReach.key(root) ?? ""))
    }
}
