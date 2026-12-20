import DrakkarModel
import DrakkarProtocol

/// The families of the tools the engine answers, by tool.
///
/// The workspace, settings, flow and connection tools change what the engine keeps for its other work too (the
/// workspaces and the agents it starts in them, the setups, what windows apply, the flows' copy, the Undo of a
/// deleted connection), so their families answer through the engine's own methods; the backlog and automation tools
/// keep nothing of the engine's and answer by themselves.
struct EngineTools: Sendable {
    /// Every tool the engine answers.
    static let names = BacklogTools.names.union(AutomationTools.names).union(WorkspaceTools.names)
        .union(SettingsTools.names).union(FlowTools.names).union(ConnectionTools.names)

    let backlog: BacklogTools
    let automations: AutomationTools
    private let families: [String: any ToolService]

    init(backlog: BacklogTools, automations: AutomationTools, link: EngineLink) {
        self.backlog = backlog
        self.automations = automations
        let families: [any ToolService] = [
            backlog, automations, WorkspaceTools(link: link), SettingsTools(link: link), FlowTools(link: link),
            ConnectionTools(link: link),
        ]
        self.families = Dictionary(
            uniqueKeysWithValues: families.flatMap { family in family.names.map { ($0, family) } }
        )
    }

    /// The family of `tool`, `nil` for a tool the engine does not answer.
    func family(of tool: String) -> (any ToolService)? {
        families[tool]
    }
}

/// The workspace tools (`HostEngine+WorkspaceTools`).
struct WorkspaceTools: ToolService {
    static var names: Set<String> { HostEngine.workspaceToolNames }

    let link: EngineLink

    var names: Set<String> { Self.names }

    nonisolated(nonsending) func answer(_ call: AgentToolCall) async -> AgentToolAnswer {
        guard let engine = try? link.engine() else { return call.unknownPane }
        return await engine.answerWorkspaceTool(call.params, at: call.place, origin: call.origin)
    }
}

/// The workspace settings tools (`HostEngine+SettingsTools`).
struct SettingsTools: ToolService {
    static var names: Set<String> { HostEngine.settingsToolNames }

    let link: EngineLink

    var names: Set<String> { Self.names }

    nonisolated(nonsending) func answer(_ call: AgentToolCall) async -> AgentToolAnswer {
        guard let engine = try? link.engine() else { return call.unknownPane }
        return await engine.answerSettingsTool(call.params, at: call.place, origin: call.origin)
    }
}

/// The flow tools (`HostEngine+FlowTools`).
struct FlowTools: ToolService {
    static var names: Set<String> { FlowMCPTools.names }

    let link: EngineLink

    var names: Set<String> { Self.names }

    nonisolated(nonsending) func answer(_ call: AgentToolCall) async -> AgentToolAnswer {
        guard let engine = try? link.engine() else { return call.unknownPane }
        // The pane's agent as the engine saw it start or speak.
        let agent = await engine.agentKind(ofPane: call.params.agentID) ?? call.agent
        return await engine.answerFlowTool(call.params, at: call.place, agent: agent)
    }
}

/// The connection tools (`HostEngine+ConnectionTools`).
struct ConnectionTools: ToolService {
    static var names: Set<String> { AutomationMCPTools.connectionNames }

    let link: EngineLink

    var names: Set<String> { Self.names }

    nonisolated(nonsending) func answer(_ call: AgentToolCall) async -> AgentToolAnswer {
        guard let engine = try? link.engine() else { return call.unknownPane }
        return await engine.answerConnectionTool(call.params, at: call.place, agent: call.agent)
    }
}
