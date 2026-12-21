import DrakkarModel
import DrakkarProtocol

/// The families of the tools the engine answers, by tool.
struct EngineTools {
    let backlog: BacklogTools
    let automations: AutomationTools
    let flows = FlowTools()
    private let families: [String: any ToolService]

    init(backlog: BacklogTools, automations: AutomationTools, link: EngineLink) {
        self.backlog = backlog
        self.automations = automations
        let families: [any ToolService] = [
            backlog, automations, WorkspaceTools(link: link), SettingsTools(link: link), flows,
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

    func answer(_ call: AgentToolCall, on engine: isolated HostEngine) async -> AgentToolAnswer {
        await engine.answerWorkspaceTool(call.params, at: call.place, origin: call.origin)
    }
}

/// The workspace settings tools (`HostEngine+SettingsTools`).
struct SettingsTools: ToolService {
    static var names: Set<String> { HostEngine.settingsToolNames }

    let link: EngineLink

    var names: Set<String> { Self.names }

    func answer(_ call: AgentToolCall, on engine: isolated HostEngine) async -> AgentToolAnswer {
        await engine.answerSettingsTool(call.params, at: call.place, origin: call.origin)
    }
}

/// The connection tools (`HostEngine+ConnectionTools`).
struct ConnectionTools: ToolService {
    static var names: Set<String> { AutomationMCPTools.connectionNames }

    let link: EngineLink

    var names: Set<String> { Self.names }

    func answer(_ call: AgentToolCall, on engine: isolated HostEngine) async -> AgentToolAnswer {
        await engine.answerConnectionTool(call.params, at: call.place, agent: call.agent)
    }
}
