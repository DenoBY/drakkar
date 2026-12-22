import DrakkarModel
import DrakkarProtocol

/// The families of the tools the engine answers, by tool.
struct EngineTools {
    let backlog: BacklogTools
    let automations: AutomationTools
    let settings = SettingsTools()
    let flows = FlowTools()
    let connections = ConnectionTools()
    /// What clients' windows apply for their agents' tools, and the answers to their reports.
    let applies = ToolApplies()
    private let families: [String: any ToolService]

    init(backlog: BacklogTools, automations: AutomationTools, link: EngineLink) {
        self.backlog = backlog
        self.automations = automations
        let families: [any ToolService] = [
            backlog, automations, WorkspaceTools(link: link), settings, flows, connections,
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
