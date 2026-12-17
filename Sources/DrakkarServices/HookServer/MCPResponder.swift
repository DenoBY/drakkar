import DrakkarModel
import Foundation
import Synchronization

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
    let responder: MCPHTTPResponder

    /// Creates the responder; `serverVersion` is Drakkar's version for `serverInfo`.
    init(tools: MCPToolSource, serverVersion: String) {
        self.tools = tools
        responder = MCPHTTPResponder(serverVersion: serverVersion, toolsWithoutHandler: Self.toolsForAnyone)
    }

    /// The whole HTTP response to `request` of `agent` in the pane `agentID`.
    func response(to request: HTTPRequest, of agent: AgentKind, agentID: String?) async -> Data {
        let answer = await responder.answer(
            to: request.body,
            agentID: agentID,
            agent: agent,
            handler: tools.current
        )
        switch answer {
        case .accepted: return HookStatus.accepted.response
        case .ok(let body): return HookStatus.ok.response(json: body)
        case .badRequest(let body): return HookStatus.badRequest.response(json: body)
        }
    }

    /// What is listed before the store is ready or without a pane; a call then says to wait.
    ///
    /// The caller may be an agent with no workspace tools, so none are listed.
    static var toolsForAnyone: [MCPTool] {
        FlowMCPTools.definitions() + BacklogMCPTools.definitions() + AutomationMCPTools.definitions()
    }
}
