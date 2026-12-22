import DrakkarModel
import DrakkarProtocol

/// The families of the tools the engine answers, by tool.
struct EngineTools {
    enum Family {
        case backlog, automations, workspaces, settings, flows, connections
    }

    let backlog: BacklogTools
    let automations: AutomationTools
    let workspaces = WorkspaceTools()
    let settings = SettingsTools()
    let flows = FlowTools()
    let connections = ConnectionTools()
    /// What clients' windows apply for their agents' tools, and the answers to their reports.
    let applies = ToolApplies()

    private static let families: [String: Family] = {
        let names: [(Family, Set<String>)] = [
            (.backlog, BacklogTools.names), (.automations, AutomationTools.names), (.workspaces, WorkspaceTools.names),
            (.settings, SettingsTools.names), (.flows, FlowTools.names), (.connections, ConnectionTools.names),
        ]
        return Dictionary(uniqueKeysWithValues: names.flatMap { family, names in names.map { ($0, family) } })
    }()

    /// The family of `tool`, `nil` for a tool the engine does not answer.
    static func family(of tool: String) -> Family? {
        families[tool]
    }
}

extension HostEngine {
    /// It runs on the engine's actor: what the engine checked before the call still holds as it starts, and a read of
    /// the engine after an await of another actor is no hop.
    func answer(_ call: AgentToolCall, by family: EngineTools.Family) async -> AgentToolAnswer {
        switch family {
        case .backlog: await tools.backlog.answer(call, on: self)
        case .automations: await tools.automations.answer(call)
        case .workspaces: await tools.workspaces.answer(call, on: self)
        case .settings: await tools.settings.answer(call, on: self)
        case .flows: await tools.flows.answer(call, on: self)
        case .connections: await tools.connections.answer(call, on: self)
        }
    }
}
