import DrakkarCore
import DrakkarServices
import Foundation

/// All of Drakkar's MCP tools behind one handler: the workspace tools, the flow tools, the workspace
/// settings tools and the backlog tools.
@MainActor  // Spelled out: a nonisolated Sendable protocol would make the class nonisolated.
final class DrakkarTools: MCPToolHandler {
    let workspaces: AgentWorkspaceBroker
    let flows: FlowToolBroker
    let workspaceSettings: WorkspaceSettingsToolBroker
    let backlog: BacklogToolBroker

    init(app: AppStore) {
        workspaces = AgentWorkspaceBroker(app: app)
        flows = FlowToolBroker(app: app)
        workspaceSettings = WorkspaceSettingsToolBroker(app: app, workspaces: workspaces)
        backlog = BacklogToolBroker(app: app)
    }

    func tools() async -> [MCPTool] {
        await workspaces.tools() + FlowMCPTools.definitions()
            + WorkspaceSettingsMCPTools.definitions(agents: workspaces.agents) + BacklogMCPTools.definitions()
    }

    func instructions(forAgent agentID: String) async -> String? {
        await workspaces.instructions(forAgent: agentID)
    }

    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        if FlowMCPTools.names.contains(tool) {
            return await flows.call(tool: tool, arguments: arguments, agentID: agentID)
        }
        if BacklogMCPTools.names.contains(tool) {
            return await backlog.call(tool: tool, arguments: arguments, agentID: agentID)
        }
        if WorkspaceSettingsMCPTools.names.contains(tool) {
            return await workspaceSettings.call(tool: tool, arguments: arguments, agentID: agentID)
        }
        return await workspaces.call(tool: tool, arguments: arguments, agentID: agentID)
    }
}
