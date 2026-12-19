import DrakkarModel
import DrakkarServices
import Foundation

/// All of Drakkar's MCP tools behind one handler: the workspace tools, the flow tools, the workspace settings tools,
/// the backlog tools, the automation tools and the connection tools.
///
/// What a caller may call goes by its pane (``AgentToolCaller``): the agent of Scratch neither sees nor can call the
/// tools of workspaces and their settings, and a pane Drakkar does not know gets nothing but an error.
@MainActor  // Spelled out: a nonisolated Sendable protocol would make the class nonisolated.
final class DrakkarTools: MCPToolHandler {
    let workspaces: AgentWorkspaceBroker
    let flows: FlowToolBroker
    let workspaceSettings: WorkspaceSettingsToolBroker
    let backlog: BacklogToolBroker
    let automations: AutomationToolBroker
    let connections: ConnectionToolBroker

    private weak var app: AppStore?

    /// The tools the agent of Scratch has.
    private static let scratchTools = FlowMCPTools.names.union(BacklogMCPTools.names).union(AutomationMCPTools.names)

    init(app: AppStore) {
        self.app = app
        workspaces = AgentWorkspaceBroker(app: app)
        flows = FlowToolBroker(app: app)
        workspaceSettings = WorkspaceSettingsToolBroker(app: app, workspaces: workspaces)
        backlog = BacklogToolBroker(app: app)
        automations = AutomationToolBroker(app: app)
        connections = ConnectionToolBroker(app: app)
    }

    func tools(forAgent agentID: String) async -> [MCPTool] {
        switch app?.toolCaller(ofAgent: agentID) {
        case .project(let place):
            await workspaces.tools() + FlowMCPTools.definitions(for: place.pane.kind)
                + WorkspaceSettingsMCPTools.definitions(agents: workspaces.agents) + BacklogMCPTools.definitions()
                + AutomationMCPTools.definitions()
        case .scratch(let pane):
            FlowMCPTools.definitions(for: pane.kind, inScratch: true) + BacklogMCPTools.definitions(inScratch: true)
                + AutomationMCPTools.definitions(inScratch: true)
        case nil:
            []
        }
    }

    func instructions(forAgent agentID: String) async -> String? {
        guard case .scratch = app?.toolCaller(ofAgent: agentID) else {
            return await workspaces.instructions(forAgent: agentID)
        }
        return Self.scratchInstructions(
            projects: app?.listedProjectsLine ?? "",
            connections: app?.connections.catalog(for: .scratch) ?? []
        )
    }

    /// What the agent of Scratch should know about its place in Drakkar, with the connections it has: every one.
    static func scratchInstructions(projects: String, connections: [ConnectionCatalog.Entry]) -> String {
        let lines = [
            "You are running inside Drakkar, in Scratch: away from any project, so there is no \"this project\" here "
                + "and Drakkar has no workspaces for you. Drakkar's tools reach all the automations of this Mac, its "
                + "connections, the flows and the backlog of any project. \(projects)",
            AgentWorkspaceBroker.automationGuideLine,
        ]
        return (lines + ConnectionCatalog.lines(of: connections, of: .scratch)).joined(separator: "\n")
    }

    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        switch app?.toolCaller(ofAgent: agentID) {
        case nil:
            return .error(DrakkarMCPTools.noPane(agentID))
        case .scratch where !Self.scratchTools.contains(tool):
            return .error("\(tool) isn't for you, the agent in Scratch: Scratch is away from projects and workspaces.")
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
        if AutomationMCPTools.connectionNames.contains(tool) {
            return await connections.call(tool: tool, arguments: arguments, agentID: agentID)
        }
        if WorkspaceSettingsMCPTools.names.contains(tool) {
            return await workspaceSettings.call(tool: tool, arguments: arguments, agentID: agentID)
        }
        return await workspaces.call(tool: tool, arguments: arguments, agentID: agentID)
    }
}
