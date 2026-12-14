#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Answers a message POSTed to Drakkar's MCP server by the agent of a pane, on this Mac's hook server and on a
/// server's hook listener alike.
package struct MCPHTTPResponder: Sendable {
    /// What the message gets back over HTTP.
    package enum Answer: Sendable, Hashable {
        /// 202 without a body: a notification or a response.
        case accepted
        /// 200 with this JSON-RPC message.
        case ok(Data)
        /// 400 with this JSON-RPC error: a body that is no request.
        case badRequest(Data)
    }

    /// Drakkar's version for `serverInfo`.
    package let serverVersion: String
    /// What `tools/list` gives when no pane is named or there is no handler yet.
    package let toolsWithoutHandler: [MCPTool]

    /// The error of a call from a pane while there is no handler yet.
    package static let notReady = "Drakkar is still starting. Try again in a few seconds."

    package init(serverVersion: String, toolsWithoutHandler: [MCPTool] = []) {
        self.serverVersion = serverVersion
        self.toolsWithoutHandler = toolsWithoutHandler
    }

    /// Answers one message.
    ///
    /// - Parameters:
    ///   - body: The POSTed body.
    ///   - agentID: The pane from `X-Drakkar-Agent`; empty counts as none.
    ///   - agent: The agent that sends it, named in the error of a call without a pane.
    ///   - handler: Who answers the tools; `nil` while it is not ready.
    /// - Returns: What to send back over HTTP.
    package func answer(
        to body: Data,
        agentID: String?,
        agent: AgentKind,
        handler: (any MCPToolHandler)?
    ) async -> Answer {
        let agentID = agentID.flatMap { $0.isEmpty ? nil : $0 }
        switch MCPProtocol.step(for: body) {
        case .accepted:
            return .accepted
        case .reply(let body):
            return .ok(body)
        case .rejected(let body):
            return .badRequest(body)
        case .initialize(let id, let version):
            var instructions: String?
            if let agentID, let handler {
                instructions = await handler.instructions(forAgent: agentID)
            }
            return .ok(
                MCPProtocol.initializeResponse(
                    id: id,
                    protocolVersion: version,
                    serverVersion: serverVersion,
                    instructions: instructions
                )
            )
        case .listTools(let id):
            var tools = toolsWithoutHandler
            if let agentID, let handler { tools = await handler.tools(forAgent: agentID) }
            return .ok(MCPProtocol.toolsResponse(id: id, tools: tools))
        case .callTool(let id, let name, let arguments):
            let result: MCPToolResult
            if let agentID, let handler {
                result = await handler.call(tool: name, arguments: arguments, agentID: agentID)
            } else if agentID == nil {
                result = .error(MCPProtocol.noAgent(agent))
            } else {
                result = .error(Self.notReady)
            }
            return .ok(MCPProtocol.callResponse(id: id, result: result))
        }
    }
}
