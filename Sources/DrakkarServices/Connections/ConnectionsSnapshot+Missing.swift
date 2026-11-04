import DrakkarCore

extension ConnectionsSnapshot {
    /// Returns the first connection named by `tools` that is not on the list.
    ///
    /// - Parameter tools: An automation's tools, such as `logs.search`; the agent's own and Drakkar's need no connection.
    /// - Returns: The connection's name, `nil` when all are there.
    package func missingConnection(ofTools tools: [String]) -> String? {
        for tool in tools {
            guard case .mcp(let server, _)? = AgentHeadlessTool(name: tool), server != AutomationInboxTools.serverName,
                !entries.contains(where: { tool.hasPrefix("\($0.name).") })
            else { continue }
            return server
        }
        return nil
    }
}
