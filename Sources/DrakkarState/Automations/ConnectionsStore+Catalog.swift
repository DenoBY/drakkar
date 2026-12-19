import DrakkarCore
import DrakkarModel

extension ConnectionsStore {
    /// The connections the agents of `target` have, as Drakkar's MCP server lists them for its agent: what it calls
    /// and the plain secrets in its environment, in the order of the user's list.
    package func catalog(for target: ConnectionTarget) -> [ConnectionCatalog.Entry] {
        snapshot.listed.compactMap { entry -> ConnectionCatalog.Entry? in
            guard let connection = entry.allowed, snapshot.reaches(entry.name, as: .agent(target)) else { return nil }
            return ConnectionCatalog.entry(of: connection)
        }
        .filter { ConnectionCatalog.isHeld($0, by: target) }
    }

    /// The connections of the project at `root` for its agents.
    package func catalog(ofProjectAt root: String) -> [ConnectionCatalog.Entry] {
        catalog(for: .project(ConnectionReach.key(root) ?? ""))
    }
}
