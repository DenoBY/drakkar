#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Answers Drakkar's MCP tools for the agents in Drakkar's panes.
///
/// The caller is the pane id from `X-Drakkar-Agent`, which only Drakkar's own panes send with the
/// token; nothing in the arguments says who is calling.
package protocol MCPToolHandler: Sendable {
    /// Returns the tools the agent in the pane `agentID` may call, with the branch types from Settings.
    ///
    /// - Parameter agentID: The pane id from `X-Drakkar-Agent`.
    /// - Returns: Its tools; none for a pane Drakkar does not know.
    func tools(forAgent agentID: String) async -> [MCPTool]

    /// Returns what the agent in the pane `agentID` should know about its place in Drakkar, for
    /// `initialize`; `nil` when there is nothing to say, such as for a pane Drakkar does not know.
    func instructions(forAgent agentID: String) async -> String?

    /// Runs a tool for the agent in the pane `agentID`.
    ///
    /// - Parameters:
    ///   - tool: A name `MCPProtocol.step` knows, which this agent may not have.
    ///   - arguments: The `arguments` object as the agent sent it, unchecked.
    ///   - agentID: The pane id from `X-Drakkar-Agent`.
    /// - Returns: The result; an unknown pane, a tool this agent does not have or bad arguments give an error result.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult
}
