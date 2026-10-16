import DrakkarCore
import DrakkarServices
import Foundation

/// All of Drakkar's MCP tools behind one handler: the workspace tools and the flow tools.
@MainActor  // Spelled out: a nonisolated Sendable protocol would make the class nonisolated.
final class DrakkarTools: MCPToolHandler {
    let workspaces: AgentWorkspaceBroker
    let flows: FlowToolBroker

    init(app: AppStore) {
        workspaces = AgentWorkspaceBroker(app: app)
        flows = FlowToolBroker(app: app)
    }

    func tools() async -> [MCPTool] {
        await workspaces.tools() + FlowMCPTools.definitions()
    }

    func instructions(forAgent agentID: String) async -> String? {
        await workspaces.instructions(forAgent: agentID)
    }

    func call(tool: String, arguments: [String: LSPAny], agentID: String) async -> MCPToolResult {
        if FlowMCPTools.names.contains(tool) {
            return await flows.call(tool: tool, arguments: arguments, agentID: agentID)
        }
        return await workspaces.call(tool: tool, arguments: arguments, agentID: agentID)
    }
}
