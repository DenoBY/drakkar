import DrakkarModel
import Foundation
import Synchronization

/// Answers Drakkar's MCP tools for the agents in Drakkar's panes; the app store provides it.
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

/// The tool handler, set once the app store is ready and read by every connection.
final class MCPToolSource: Sendable {
    private let handler = Mutex<(any MCPToolHandler)?>(nil)

    func set(_ handler: any MCPToolHandler) {
        self.handler.withLock { $0 = handler }
    }

    var current: (any MCPToolHandler)? {
        handler.withLock { $0 }
    }
}

/// Answers a POST to `/mcp`.
struct MCPResponder: Sendable {
    let tools: MCPToolSource
    /// Drakkar's version for `serverInfo`.
    let serverVersion: String

    /// The whole HTTP response to `request`.
    func response(to request: HTTPRequest) async -> Data {
        let agent = request.header(HookHeader.agent).flatMap { $0.isEmpty ? nil : $0 }
        let handler = tools.current
        switch MCPProtocol.step(for: request.body) {
        case .accepted:
            return HTTPStatus.accepted.response
        case .reply(let body):
            return HTTPStatus.ok.response(json: body)
        case .rejected(let body):
            return HTTPStatus.badRequest.response(json: body)
        case .initialize(let id, let version):
            var instructions: String?
            if let agent, let handler {
                instructions = await handler.instructions(forAgent: agent)
            }
            let body = MCPProtocol.initializeResponse(
                id: id,
                protocolVersion: version,
                serverVersion: serverVersion,
                instructions: instructions
            )
            return HTTPStatus.ok.response(json: body)
        case .listTools(let id):
            var list = Self.toolsForAnyone
            if let agent, let handler { list = await handler.tools(forAgent: agent) }
            return HTTPStatus.ok.response(json: MCPProtocol.toolsResponse(id: id, tools: list))
        case .callTool(let id, let name, let arguments):
            let result: MCPToolResult
            if let agent, let handler {
                result = await handler.call(tool: name, arguments: arguments, agentID: agent)
            } else if agent == nil {
                result = .error(Self.noAgent(request.head.agentKind))
            } else {
                result = .error(Self.notReady)
            }
            return HTTPStatus.ok.response(json: MCPProtocol.callResponse(id: id, result: result))
        }
    }

    /// What is listed before the store is ready or without a pane; a call then says to wait.
    ///
    /// The caller may be an agent with no workspace tools, so none are listed.
    static var toolsForAnyone: [MCPTool] {
        FlowMCPTools.definitions() + BacklogMCPTools.definitions() + AutomationMCPTools.definitions()
    }

    /// The error of a call no pane is named for, from the agent `kind`.
    static func noAgent(_ kind: AgentKind) -> String {
        "Drakkar does not know which agent is calling: this \(kind.name) was not started in a Drakkar pane."
    }
    static let notReady = "Drakkar is still starting. Try again in a few seconds."
}
