import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// Drakkar's MCP tools the engine answers for the agents of its machine's projects, so a server's agents have them with
// no Mac: through the hook listener's `/mcp` on a server, and through `agent.tool` for this Mac's window, which answers
// the rest itself and tells the user what changed. The caller is only the pane `X-Drakkar-Agent` names, as the engine
// placed it, or the Scratch of the window that asks for an automation, flow or backlog tool.
extension HostEngine {
    /// The tools the engine answers.
    static let engineToolNames = BacklogMCPTools.names.union(FlowMCPTools.names).union(workspaceToolNames)
        .union(automationToolNames).union(settingsToolNames)

    /// The tools the engine answers only for an agent's own call to `/mcp`: the workspace settings tool that saves the
    /// settings, which the Mac owns.
    static let agentOnlyToolNames = workspaceToolNames.union(settingsToolNames).subtracting(clientToolNames)

    /// The workspace and workspace settings tools the engine answers for the Mac's window too: what only the window
    /// knows comes as ``PaneToolFacts``, and what only it can do it applies
    /// (``AgentToolAnswer/apply``) or shows as its own (``AgentToolAnswer/change``).
    static let clientToolNames: Set<String> = [
        DrakkarMCPTools.workspaceInfo, DrakkarMCPTools.listWorkspaces, DrakkarMCPTools.workspaceStatus,
        WorkspaceSettingsMCPTools.workspaceSettings, WorkspaceSettingsMCPTools.workspaceSetupGuide,
        WorkspaceSettingsMCPTools.runWorkspaceSetup, WorkspaceSettingsMCPTools.tryWorkspaceSetup,
        DrakkarMCPTools.addWorkspaceProject, DrakkarMCPTools.createWorkspaces, DrakkarMCPTools.mergeWorkspace,
        DrakkarMCPTools.deleteWorkspace,
    ]

    /// Runs one of the engine's tools for the agent of the pane `params` names.
    ///
    /// - Parameters:
    ///   - params: The pane, the tool and its arguments.
    ///   - origin: The client that asks, `nil` for the agent's own call to `/mcp`.
    ///   - agent: The caller's agent as its call names it, which a flow change names when the engine has not seen the
    ///     pane's agent start or speak.
    /// - Returns: The answer; an unknown pane, one outside every project or a tool the engine does not answer gets an
    ///   error the agent reads. A client gets no settings tool that saves the settings, as the Mac's window answers its
    ///   agents' own, a connection tool only with ``PaneToolFacts/connection``, and a flow tool only with
    ///   ``PaneToolFacts/flow``: the window applies the change itself. A client's report of what it applied is
    ///   answered even once the pane went, as a trial's after its call was answered.
    func answerTool(_ params: AgentToolParams, origin: String? = nil, agent: AgentKind = .defaultAgent) async
        -> AgentToolAnswer
    {
        if let origin, let answer = await answerWindowCall(params, origin: origin, agent: agent) { return answer }
        guard let place = toolPlace(of: params.agentID) else {
            if let folder = scratchAgents[params.agentID], Self.scratchToolNames.contains(params.tool) {
                return await answerScratchConnectionTool(params, folder: folder, agent: agent)
            }
            return AgentToolAnswer(text: Self.unknownPane(params.agentID), isError: true)
        }
        guard Self.engineToolNames.contains(params.tool),
            origin == nil || !Self.agentOnlyToolNames.contains(params.tool)
        else {
            return AgentToolAnswer(text: DrakkarMCPTools.noTool(params.tool), isError: true)
        }
        if FlowMCPTools.names.contains(params.tool) {
            // The pane's agent as the engine saw it start or speak.
            return await answerFlowTool(params, at: place, agent: turns[params.agentID]?.kind ?? agent)
        }
        if Self.workspaceToolNames.contains(params.tool) {
            return await answerWorkspaceTool(params, at: place, origin: origin)
        }
        if AutomationMCPTools.connectionNames.contains(params.tool) {
            return await answerConnectionTool(params, at: place, agent: agent)
        }
        if Self.automationToolNames.contains(params.tool) { return await answerAutomationTool(params, at: place) }
        if Self.settingsToolNames.contains(params.tool) {
            return await answerSettingsTool(params, at: place, origin: origin)
        }
        return await answerBacklogTool(params, at: place, origin: origin)
    }

    /// Answers a client's report of what it applied, and a call the engine places no pane for: an automation, flow,
    /// backlog or connection tool of the agent of the window's Scratch, and a flow or connection tool without the
    /// window's facts, which no client gets.
    ///
    /// The window's word that the caller is its Scratch's agent holds only for a pane the engine placed in no project;
    /// a backlog or flow tool of Scratch only on this Mac, whose host keeps the backlogs and the flows Scratch reaches.
    /// The window asks every machine for the automations of Scratch.
    ///
    /// - Returns: The answer, `nil` for a call of a pane the engine placed.
    private func answerWindowCall(_ params: AgentToolParams, origin: String, agent: AgentKind) async
        -> AgentToolAnswer?
    {
        let noTool = AgentToolAnswer(text: DrakkarMCPTools.noTool(params.tool), isError: true)
        switch params.context {
        case .applied(let applied, let rows):
            return await answerApplied(applied, origin: origin, agentID: params.agentID, rows: rows)
        case .scratch(let facts):
            return await answerScratchCall(params, facts: facts, origin: origin, agent: agent)
        case .pane(.flow), .pane(.connection):
            return nil
        case .agent, .pane:
            let needsFacts = FlowMCPTools.names.union(AutomationMCPTools.connectionNames).contains(params.tool)
            return needsFacts ? noTool : nil
        }
    }

    /// Answers a client's call that says the caller is the agent of its Scratch.
    private func answerScratchCall(
        _ params: AgentToolParams,
        facts: ScratchToolFacts,
        origin: String,
        agent: AgentKind
    ) async -> AgentToolAnswer {
        let noTool = AgentToolAnswer(text: DrakkarMCPTools.noTool(params.tool), isError: true)
        if places.workspace(of: params.agentID) != nil {
            return AgentToolAnswer(text: Self.notScratch(params.agentID), isError: true)
        }
        switch facts {
        case .automation:
            guard AutomationMCPTools.automationNames.contains(params.tool) else { return noTool }
            return await answerScratchAutomationTool(params)
        case .backlog(let facts):
            guard BacklogMCPTools.names.contains(params.tool), role.servesScratchBacklogAndFlows else { return noTool }
            return await answerScratchBacklogTool(params, facts: facts, origin: origin)
        case .flow:
            guard FlowMCPTools.names.contains(params.tool), role.servesScratchBacklogAndFlows else { return noTool }
            return await answerFlowTool(params, at: nil, agent: agent)
        case .connection(_, let folder):
            guard AutomationMCPTools.connectionNames.contains(params.tool) else { return noTool }
            return await answerScratchConnectionTool(params, folder: folder, agent: agent)
        }
    }

    /// The error of a call that names the pane `agentID` the agent of Scratch, which the engine placed in a project.
    static func notScratch(_ agentID: String) -> String {
        "Drakkar placed pane \(agentID) in a project, not in Scratch; this call cannot use Scratch's tools."
    }

    /// Where the pane `agentID` works, as the engine placed it, looked up again after each await of a tool.
    ///
    /// `nil` for a pane the engine does not know, one outside every project, or a retired one: its agent is stopped, its
    /// folder going, and it changes nothing.
    func toolPlace(of agentID: String) -> AgentWorkspace? {
        guard turns[agentID]?.turn.isRetired != true else { return nil }
        return places.workspace(of: agentID)
    }

    /// The tools the agent of the pane `agentID` gets from the engine: none for a pane it does not know or one outside
    /// every project.
    func tools(forAgent agentID: String) -> [MCPTool] {
        guard toolPlace(of: agentID) != nil else {
            return scratchAgents[agentID] != nil ? scratchToolDefinitions() : []
        }
        let branchTypes = flows.macSettings?.branchTypes ?? BranchName.defaultTypes
        return Self.workspaceToolDefinitions(agents: deleter.agents, branchTypes: branchTypes)
            + FlowMCPTools.definitions()
            + BacklogMCPTools.definitions() + automationToolDefinitions()
            + WorkspaceSettingsMCPTools.definitions(agents: deleter.agents)
    }

    /// The error of a call from a pane the engine does not know.
    static func unknownPane(_ agentID: String) -> String {
        DrakkarMCPTools.noPane(agentID)
    }

    // MARK: - `/mcp`

    /// Answers a POST to the hook listener's `/mcp`: Drakkar's MCP server for the agents of a server.
    ///
    /// - Returns: The HTTP answer: 202 for a notification, 400 for a body that is no request, else the JSON-RPC reply.
    nonisolated func mcpAnswer(_ request: HookRequest) async -> HookAnswer {
        let answer = await MCPHTTPResponder(serverVersion: identity.build).answer(
            to: Data(request.body),
            agentID: request.agentID,
            agent: request.agent,
            handler: EngineMCPTools(engine: self, agent: request.agent)
        )
        switch answer {
        case .accepted: return .accepted
        case .ok(let body): return .json([UInt8](body))
        case .badRequest(let body): return HookAnswer(status: 400, body: [UInt8](body), contentType: "application/json")
        }
    }
}

/// The engine's tools for one `/mcp` request of the agent `agent`.
private struct EngineMCPTools: MCPToolHandler {
    let engine: HostEngine
    let agent: AgentKind

    func tools(forAgent agentID: String) async -> [MCPTool] {
        await engine.tools(forAgent: agentID)
    }

    func instructions(forAgent agentID: String) async -> String? {
        await engine.instructions(forAgent: agentID)
    }

    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        let params = AgentToolParams(agentID: agentID, tool: tool, arguments: arguments)
        return await engine.answerTool(params, agent: agent).result
    }
}
