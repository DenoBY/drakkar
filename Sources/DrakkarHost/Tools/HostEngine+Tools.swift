import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// Drakkar's MCP tools the engine answers for the agents of its machine, so a server's agents have them with no Mac:
// through the hook listener's `/mcp` on a server, and through `agent.tool` for this Mac's window, which tells what only
// it knows, applies what the answer asks and tells the user what changed; the window answers only
// `save_workspace_settings` itself. The caller is only the pane `X-Drakkar-Agent` names, as the engine placed it, or the
// Scratch of the window that asks for an automation, flow, backlog or connection tool.
extension HostEngine {
    /// The tools the engine answers only for an agent's own call to `/mcp`: the workspace settings tool that saves the
    /// settings, which the Mac owns.
    static let agentOnlyToolNames = WorkspaceTools.names.union(SettingsTools.names).subtracting(clientToolNames)

    /// The workspace and workspace settings tools the engine answers for the Mac's window too: what only the window
    /// knows comes as ``PaneToolFacts``, and what only it can do it applies
    /// (``AgentToolAnswer/apply``) or shows as its own (``AgentToolAnswer/change``).
    static let clientToolNames: Set<String> = [
        DrakkarMCPTools.workspaceInfo, DrakkarMCPTools.listWorkspaces, DrakkarMCPTools.workspaceStatus,
        WorkspaceSettingsMCPTools.workspaceSettings, WorkspaceSettingsMCPTools.workspaceSetupGuide,
        WorkspaceSettingsMCPTools.runWorkspaceSetup, WorkspaceSettingsMCPTools.tryWorkspaceSetup,
        DrakkarMCPTools.addWorkspaceProject, DrakkarMCPTools.createWorkspaces, DrakkarMCPTools.mergeWorkspace,
        DrakkarMCPTools.deleteWorkspace, DrakkarMCPTools.messageWorkspace,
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
    func answerTool(_ params: AgentToolParams, origin: String? = nil, agent: AgentKind) async -> AgentToolAnswer {
        if let origin, let answer = await answerWindowCall(params, origin: origin, agent: agent) { return answer }
        guard let place = toolPlace(of: params.agentID) else {
            guard let folder = turns.scratchFolders[params.agentID] else {
                return AgentToolAnswer(text: DrakkarMCPTools.noPane(params.agentID), isError: true)
            }
            guard ConnectionTools.scratchNames.contains(params.tool) else {
                return AgentToolAnswer(text: DrakkarMCPTools.scratchRefusal(params.tool), isError: true)
            }
            return await tools.connections.answerScratch(params, folder: folder, agent: agent, on: self)
        }
        guard let family = EngineTools.family(of: params.tool),
            origin == nil || !Self.agentOnlyToolNames.contains(params.tool)
        else {
            return AgentToolAnswer(text: DrakkarMCPTools.noTool(params.tool), isError: true)
        }
        let call = AgentToolCall(params: params, place: place, origin: origin, agent: agent)
        return await answer(call, by: family)
    }

    func answerClientTool(_ params: AgentToolParams, origin: String) async -> AgentToolAnswer {
        await answerTool(params, origin: origin, agent: turns.kind(of: params.agentID))
    }

    /// Answers a client's report of what it applied, and a call the engine places no pane for: an automation, flow,
    /// backlog or connection tool of the agent of the window's Scratch, and a flow or connection tool without the
    /// window's facts, which no client gets.
    ///
    /// The window's word that the caller is its Scratch's agent holds only for a pane the engine placed in no project;
    /// a backlog, flow or connection tool of Scratch only on this Mac, whose host keeps the backlogs, the flows and the
    /// connections Scratch reaches, and the folder it names for the file tools only once checked. The window asks every
    /// machine for the automations of Scratch.
    ///
    /// - Returns: The answer, `nil` for a call of a pane the engine placed.
    private func answerWindowCall(_ params: AgentToolParams, origin: String, agent: AgentKind) async
        -> AgentToolAnswer?
    {
        let noTool = AgentToolAnswer(text: DrakkarMCPTools.noTool(params.tool), isError: true)
        switch params.context {
        case .applied(let applied, let rows):
            return await tools.applies.answer(applied, origin: origin, agentID: params.agentID, rows: rows, on: self)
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
        let noTool = AgentToolAnswer(text: DrakkarMCPTools.scratchRefusal(params.tool), isError: true)
        if places.workspace(of: params.agentID) != nil {
            return AgentToolAnswer(text: Self.notScratch(params.agentID), isError: true)
        }
        switch facts {
        case .automation:
            guard AutomationMCPTools.automationNames.contains(params.tool) else { return noTool }
            return await tools.automations.answerScratch(params)
        case .backlog(let facts):
            guard BacklogMCPTools.names.contains(params.tool), role.servesScratchBacklogAndFlows else { return noTool }
            return await tools.backlog.answerScratch(params, facts: facts, origin: origin)
        case .flow:
            guard FlowMCPTools.names.contains(params.tool), role.servesScratchBacklogAndFlows else { return noTool }
            return await tools.flows.answer(params, at: nil, agent: agent, on: self)
        case .connection(_, let told):
            guard AutomationMCPTools.connectionNames.contains(params.tool), role.servesWindowScratchConnections else {
                return noTool
            }
            let folder = SSHLocalFolders.scratchFolder(told, home: homeFolder, canonical: PathKey.realIfPresent)
            return await tools.connections.answerScratch(params, folder: folder, agent: agent, on: self)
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

    /// The agent of the pane `agentID` as the engine saw it start or speak, `nil` before it did.
    func agentKind(ofPane agentID: String) -> AgentKind? {
        turns[agentID]?.kind
    }

    /// The session the agent of the pane `agentID` is on, `nil` before the engine learns it.
    func sessionID(ofPane agentID: String) -> String? {
        turns[agentID]?.turn.sessionID
    }

    // MARK: - `/mcp`

    package nonisolated func ownTools(for agent: AgentKind) -> any MCPToolHandler {
        EngineMCPTools(engine: self, agent: agent)
    }

    nonisolated func mcpAnswer(_ request: HookRequest) async -> HookAnswer {
        let answer = await MCPHTTPResponder(serverVersion: identity.version).answer(
            to: Data(request.body),
            agentID: request.agentID,
            agent: request.agent,
            tools: role.windowAnswersTools ? window.tools : MCPToolSource(ownTools(for: request.agent))
        )
        return HookAnswer(answer)
    }
}

protocol AgentCallsEngine: AreaEngine {
    func toolList(forAgent agentID: String, agent: AgentKind) async -> AgentToolList
    func answerTool(_ params: AgentToolParams, origin: String?, agent: AgentKind) async -> AgentToolAnswer
}

extension HostEngine: AgentCallsEngine {}

/// The engine's tools for one `/mcp` request of the agent `agent`.
private struct EngineMCPTools: MCPToolHandler {
    let engine: any AgentCallsEngine
    let agent: AgentKind

    func tools(forAgent agentID: String) async -> [MCPTool] {
        await engine.toolList(forAgent: agentID, agent: agent).tools
    }

    func instructions(forAgent agentID: String) async -> String? {
        await engine.toolList(forAgent: agentID, agent: agent).instructions
    }

    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        let params = AgentToolParams(agentID: agentID, tool: tool, arguments: arguments)
        return await engine.answerTool(params, origin: nil, agent: agent).result
    }
}
