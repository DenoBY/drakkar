import DrakkarCore
import DrakkarModel

extension ConnectionsSnapshot {
    /// Returns the first connection named by `tools` that is not on the list.
    ///
    /// - Parameter tools: An automation's tools, such as `primrose.logs.search` or `secret(TOKEN)`; the agent's own and Drakkar's need no connection.
    /// - Returns: The connection's name, `nil` when all are there.
    package func missingConnection(ofTools tools: [String]) -> String? {
        connectionNames(ofTools: tools).first { $0 != AutomationInboxTools.serverName && entry(named: $0) == nil }
    }
}
