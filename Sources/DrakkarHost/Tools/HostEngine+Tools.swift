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
// placed it (SEC-5).
extension HostEngine {
    /// The tools the engine answers.
    static let engineToolNames = BacklogMCPTools.names.union(FlowMCPTools.names).union(workspaceToolNames)
        .union(automationToolNames).union(settingsToolNames)

    /// The tools the engine answers only for an agent's own call to `/mcp`: the Mac's window answers its agents' flow,
    /// workspace, automation and workspace settings tools itself.
    static let agentOnlyToolNames = FlowMCPTools.names.union(workspaceToolNames).union(automationToolNames)
        .union(settingsToolNames)

    /// Runs one of the engine's tools for the agent of the pane `params` names.
    ///
    /// - Parameters:
    ///   - params: The pane, the tool and its arguments.
    ///   - origin: The client that asks, `nil` for the agent's own call to `/mcp`.
    ///   - agent: The caller's agent as its call names it, which a flow change names when the engine has not seen the
    ///     pane's agent start or speak.
    /// - Returns: The answer; an unknown pane, one outside every project or a tool the engine does not answer gets an
    ///   error the agent reads. A client gets no flow, workspace or automation tool: the Mac's window answers its agents' own.
    func answerTool(_ params: AgentToolParams, origin: String? = nil, agent: AgentKind = .defaultAgent) async
        -> AgentToolAnswer
    {
        guard let place = toolPlace(of: params.agentID) else {
            if scratchAgents.contains(params.agentID), Self.scratchToolNames.contains(params.tool) {
                return await answerScratchTool(params)
            }
            return AgentToolAnswer(text: Self.unknownPane(params.agentID), isError: true)
        }
        guard Self.engineToolNames.contains(params.tool),
            origin == nil || !Self.agentOnlyToolNames.contains(params.tool)
        else {
            return AgentToolAnswer(text: "Drakkar has no tool \(params.tool).", isError: true)
        }
        if FlowMCPTools.names.contains(params.tool) {
            // The pane's agent as the engine saw it start or speak.
            return await answerFlowTool(params, at: place, agent: turns[params.agentID]?.kind ?? agent)
        }
        if Self.workspaceToolNames.contains(params.tool) { return await answerWorkspaceTool(params, at: place) }
        if Self.automationToolNames.contains(params.tool) { return await answerAutomationTool(params, at: place) }
        if Self.settingsToolNames.contains(params.tool) { return await answerSettingsTool(params, at: place) }
        return await answerBacklogTool(params, at: place, origin: origin)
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
        guard places.workspace(of: agentID) != nil else {
            return scratchAgents.contains(agentID) ? scratchToolDefinitions() : []
        }
        let branchTypes = flows.macSettings?.branchTypes ?? BranchName.defaultTypes
        return Self.workspaceToolDefinitions(agents: deleter.agents, branchTypes: branchTypes)
            + FlowMCPTools.definitions()
            + BacklogMCPTools.definitions() + automationToolDefinitions()
            + WorkspaceSettingsMCPTools.definitions(agents: deleter.agents)
    }

    /// The error of a call from a pane the engine does not know.
    static func unknownPane(_ agentID: String) -> String {
        "Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools."
    }

    // MARK: - `/mcp`

    /// Answers a POST to the hook listener's `/mcp`: Drakkar's MCP server for the agents of a server.
    ///
    /// - Returns: The HTTP answer: 202 for a notification, 400 for a body that is no request, else the JSON-RPC reply.
    nonisolated func mcpAnswer(_ request: HookRequest) async -> HookAnswer {
        let agentID = request.agentID.flatMap { $0.isEmpty ? nil : $0 }
        switch MCPProtocol.step(for: Data(request.body)) {
        case .accepted:
            return .accepted
        case .reply(let body):
            return .json([UInt8](body))
        case .rejected(let body):
            return HookAnswer(status: 400, body: [UInt8](body), contentType: "application/json")
        case .initialize(let id, let version):
            var instructions: String?
            if let agentID { instructions = await self.instructions(forAgent: agentID) }
            let body = MCPProtocol.initializeResponse(
                id: id,
                protocolVersion: version,
                serverVersion: identity.build,
                instructions: instructions
            )
            return .json([UInt8](body))
        case .listTools(let id):
            var tools: [MCPTool] = []
            if let agentID { tools = await self.tools(forAgent: agentID) }
            return .json([UInt8](MCPProtocol.toolsResponse(id: id, tools: tools)))
        case .callTool(let id, let name, let arguments):
            let result: MCPToolResult
            if let agentID {
                let params = AgentToolParams(agentID: agentID, tool: name, arguments: arguments)
                result = await answerTool(params, agent: request.agent).result
            } else {
                result = .error(MCPProtocol.noAgent(request.agent))
            }
            return .json([UInt8](MCPProtocol.callResponse(id: id, result: result)))
        }
    }
}
