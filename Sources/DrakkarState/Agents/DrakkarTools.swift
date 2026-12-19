import DrakkarModel
import DrakkarServices
import Foundation

/// All of Drakkar's MCP tools behind one handler: the workspace tools, the flow tools, the workspace settings tools,
/// the backlog tools, the automation tools and the connection tools.
///
/// What a caller may call goes by its pane (``AgentToolCaller``): the agent of Scratch neither sees nor can call the
/// tools of workspaces and their settings, and a pane Drakkar does not know gets nothing but an error. The list and the
/// instructions are this Mac's host's (``AppStore/toolList(forAgent:)``), as a server's agents get them.
@MainActor  // Spelled out: a nonisolated Sendable protocol would make the class nonisolated.
final class DrakkarTools: MCPToolHandler {
    let workspaces: AgentWorkspaceBroker
    let flows: FlowToolBroker
    let workspaceSettings: WorkspaceSettingsToolBroker
    let backlog: BacklogToolBroker
    let automations: AutomationToolBroker

    private weak var app: AppStore?

    /// The tools the window has a broker of the agent of Scratch call: the others are no tools of Scratch.
    private static let scratchTools = FlowMCPTools.names.union(BacklogMCPTools.names).union(AutomationMCPTools.names)

    init(app: AppStore) {
        self.app = app
        workspaces = AgentWorkspaceBroker(app: app)
        flows = FlowToolBroker(app: app)
        workspaceSettings = WorkspaceSettingsToolBroker(app: app, workspaces: workspaces)
        backlog = BacklogToolBroker(app: app)
        automations = AutomationToolBroker(app: app)
    }

    func tools(forAgent agentID: String) async -> [MCPTool] {
        await app?.toolList(forAgent: agentID).tools ?? []
    }

    func instructions(forAgent agentID: String) async -> String? {
        await app?.toolList(forAgent: agentID).instructions
    }

    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        switch app?.toolCaller(ofAgent: agentID) {
        case nil:
            return .error(DrakkarMCPTools.noPane(agentID))
        case .scratch where !Self.scratchTools.contains(tool):
            return .error(DrakkarMCPTools.scratchRefusal(tool))
        case .scratch, .project:
            break
        }
        if FlowMCPTools.names.contains(tool) {
            return await flows.call(tool: tool, arguments: arguments, agentID: agentID)
        }
        if BacklogMCPTools.names.contains(tool) {
            return await backlog.call(tool: tool, arguments: arguments, agentID: agentID)
        }
        if AutomationMCPTools.automationNames.contains(tool) {
            return await automations.call(tool: tool, arguments: arguments, agentID: agentID)
        }
        if AutomationMCPTools.connectionNames.contains(tool), let app {
            return await app.answerConnectionTool(tool, arguments: arguments, agentID: agentID)
        }
        if WorkspaceSettingsMCPTools.names.contains(tool) {
            return await workspaceSettings.call(tool: tool, arguments: arguments, agentID: agentID)
        }
        return await workspaces.call(tool: tool, arguments: arguments, agentID: agentID)
    }
}
