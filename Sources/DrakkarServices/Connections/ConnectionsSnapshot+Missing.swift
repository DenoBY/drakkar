import DrakkarCore
import DrakkarModel

extension ConnectionsSnapshot {
    /// Returns the first connection named by `tools` that is not on the list.
    ///
    /// - Parameter tools: An automation's tools, such as `primrose.logs.search` or `secret(TOKEN)`; the agent's own and Drakkar's need no connection.
    /// - Returns: The connection's name, `nil` when all are there.
    package func missingConnection(ofTools tools: [String]) -> String? {
        missingConnections(ofTools: tools).first
    }

    /// Returns the connections named by `tools` that are not on the list, each once in their order.
    ///
    /// - Parameter tools: An automation's tools, such as `primrose.logs.search` or `secret(TOKEN)`; the agent's own and Drakkar's need no connection.
    /// - Returns: The connections' names, empty when all are there.
    package func missingConnections(ofTools tools: [String]) -> [String] {
        connectionNames(ofTools: tools).filter { $0 != AutomationInboxTools.serverName && entry(named: $0) == nil }
    }
}
