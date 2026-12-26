import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a call of one of Drakkar's MCP tools is, and what the asking window tells the engine with it that the engine
/// does not know.
package enum ToolContext: Hashable, Sendable {
    /// No facts: the agent's own call to `/mcp`, or a window's call that has none to tell, such as a Merge or Delete
    /// whose Review is not ready.
    case agent
    /// A window's call for the agent of a pane the engine placed in a project.
    case pane(PaneToolFacts)
    /// A window's call for the agent of its Scratch, which no host places: the engine believes it of no pane it placed
    /// in a project.
    case scratch(ScratchToolFacts)
    /// A window's report of what the engine's answer to the same call had it apply, with what it shows of the caller's
    /// project by then.
    case applied(WorkspaceToolApplied, rows: WorkspaceRowsFacts?)

    /// What the window shows of the workspaces of the caller's project, when the call carries it.
    package var rows: WorkspaceRowsFacts? {
        switch self {
        case .pane(let facts): facts.rows
        case .applied(_, let rows): rows
        case .agent, .scratch: nil
        }
    }
}

/// What this Mac's window tells the engine of a call by the agent of a pane in a project, by the tool.
package enum PaneToolFacts: Hashable, Sendable {
    /// An automation tool's.
    case automation(AutomationToolFacts)
    /// A connection tool's.
    case connection(ConnectionToolFacts)
    /// A flow tool's: the window applies the change itself and answers with what it did.
    case flow
    /// `workspace_settings`'s, and with the rows `run_workspace_setup`'s and `try_workspace_setup`'s.
    case settings(SettingsToolFacts, rows: WorkspaceRowsFacts?)
    /// `workspace_info`'s.
    case workspaceInfo(WorkspaceInfoFacts)
    /// `list_workspaces`', `workspace_status`', `add_workspace_project`'s.
    case rows(WorkspaceRowsFacts)
    /// `create_workspaces`'.
    case creation(CreationToolFacts, rows: WorkspaceRowsFacts)
    /// `merge_workspace`'s, and with the rows `delete_workspace`'s.
    case change(WorkspaceChangeFacts, rows: WorkspaceRowsFacts?)

    /// What the window shows of the workspaces of the caller's project, when the call carries it.
    package var rows: WorkspaceRowsFacts? {
        switch self {
        case .settings(_, let rows), .change(_, let rows): rows
        case .rows(let rows), .creation(_, let rows): rows
        case .automation, .connection, .flow, .workspaceInfo: nil
        }
    }
}

/// What a window tells the engine of a call by the agent of its Scratch, by the tool.
package enum ScratchToolFacts: Hashable, Sendable {
    /// An automation tool's; every machine the window shows is asked.
    case automation(AutomationToolFacts)
    /// A flow tool's: the projects that chose each flow, by its slug.
    case flow(chosenBy: [String: [String]])
    /// A backlog tool's.
    case backlog(BacklogToolFacts)
    /// A connection tool's, with the folder of the pane of Scratch, where an SSH connection's file tools copy.
    case connection(ConnectionToolFacts, folder: String)
}

// The wire keeps the shape of the optional fields of each fact, as Mac and host sent before.
extension AgentToolParams: Codable {
    private enum CodingKeys: String, CodingKey {
        case agentID, tool, arguments, automation, settings, flow, backlog, workspaceInfo, rows, creation, applied
        case change, connection
    }

    /// ``AutomationToolFacts`` as the wire has it, with whose agent calls.
    private struct WireAutomation: Codable {
        var inScratch: Bool
        var machine: AutomationToolFacts.Machine?
        var projects: [ListedProject]
        var takenNames: [String]
        var place: String?
        var newAgent: AgentKind?

        init(_ facts: AutomationToolFacts, inScratch: Bool) {
            self.inScratch = inScratch
            machine = facts.machine
            projects = facts.projects
            takenNames = facts.takenNames
            place = facts.place
            newAgent = facts.newAgent
        }

        var facts: AutomationToolFacts {
            AutomationToolFacts(
                machine: machine,
                projects: projects,
                takenNames: takenNames,
                place: place,
                newAgent: newAgent
            )
        }
    }

    /// ``ConnectionToolFacts`` as the wire has them, with whose agent calls and the folder of Scratch's.
    private struct WireConnection: Codable {
        var inScratch: Bool
        var folder: String?
        var users: [ConnectionUser]?
        var place: String?
    }

    /// A flow tool's facts as the wire has them.
    private struct WireFlow: Codable {
        var inScratch: Bool
        var chosenBy: [String: [String]]?
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = try container.decode(String.self, forKey: .agentID)
        tool = try container.decode(String.self, forKey: .tool)
        arguments = try container.decode([String: JSONValue].self, forKey: .arguments)
        context = try Self.context(in: container)
    }

    private static func context(in container: KeyedDecodingContainer<CodingKeys>) throws -> ToolContext {
        let rows = try container.decodeIfPresent(WorkspaceRowsFacts.self, forKey: .rows)
        if let applied = try container.decodeIfPresent(WorkspaceToolApplied.self, forKey: .applied) {
            return .applied(applied, rows: rows)
        }
        let automation = try container.decodeIfPresent(WireAutomation.self, forKey: .automation)
        let flow = try container.decodeIfPresent(WireFlow.self, forKey: .flow)
        if let automation, automation.inScratch { return .scratch(.automation(automation.facts)) }
        if let backlog = try container.decodeIfPresent(BacklogToolFacts.self, forKey: .backlog) {
            return .scratch(.backlog(backlog))
        }
        if let flow, flow.inScratch { return .scratch(.flow(chosenBy: flow.chosenBy ?? [:])) }
        if let connection = try container.decodeIfPresent(WireConnection.self, forKey: .connection) {
            let facts = ConnectionToolFacts(users: connection.users, place: connection.place)
            guard connection.inScratch else { return .pane(.connection(facts)) }
            return .scratch(.connection(facts, folder: connection.folder ?? ""))
        }
        if let automation { return .pane(.automation(automation.facts)) }
        if flow != nil { return .pane(.flow) }
        return try workspaceContext(in: container, rows: rows)
    }

    /// The context of a workspace tool's call, `.agent` for one with no facts.
    private static func workspaceContext(
        in container: KeyedDecodingContainer<CodingKeys>,
        rows: WorkspaceRowsFacts?
    ) throws -> ToolContext {
        if let change = try container.decodeIfPresent(WorkspaceChangeFacts.self, forKey: .change) {
            return .pane(.change(change, rows: rows))
        }
        if let creation = try container.decodeIfPresent(CreationToolFacts.self, forKey: .creation) {
            return rows.map { .pane(.creation(creation, rows: $0)) } ?? .agent
        }
        if let settings = try container.decodeIfPresent(SettingsToolFacts.self, forKey: .settings) {
            return .pane(.settings(settings, rows: rows))
        }
        if let info = try container.decodeIfPresent(WorkspaceInfoFacts.self, forKey: .workspaceInfo) {
            return .pane(.workspaceInfo(info))
        }
        return rows.map { .pane(.rows($0)) } ?? .agent
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(agentID, forKey: .agentID)
        try container.encode(tool, forKey: .tool)
        try container.encode(arguments, forKey: .arguments)
        try container.encodeIfPresent(context.rows, forKey: .rows)
        switch context {
        case .agent:
            break
        case .pane(let facts):
            try Self.encode(facts, in: &container)
        case .scratch(.automation(let facts)):
            try container.encode(WireAutomation(facts, inScratch: true), forKey: .automation)
        case .scratch(.flow(let chosenBy)):
            try container.encode(WireFlow(inScratch: true, chosenBy: chosenBy), forKey: .flow)
        case .scratch(.backlog(let facts)):
            try container.encode(facts, forKey: .backlog)
        case .scratch(.connection(let facts, let folder)):
            let wire = WireConnection(inScratch: true, folder: folder, users: facts.users, place: facts.place)
            try container.encode(wire, forKey: .connection)
        case .applied(let applied, _):
            try container.encode(applied, forKey: .applied)
        }
    }

    private static func encode(_ facts: PaneToolFacts, in container: inout KeyedEncodingContainer<CodingKeys>) throws {
        switch facts {
        case .automation(let facts):
            try container.encode(WireAutomation(facts, inScratch: false), forKey: .automation)
        case .connection(let facts):
            let wire = WireConnection(inScratch: false, users: facts.users, place: facts.place)
            try container.encode(wire, forKey: .connection)
        case .flow:
            try container.encode(WireFlow(inScratch: false), forKey: .flow)
        case .settings(let facts, _):
            try container.encode(facts, forKey: .settings)
        case .workspaceInfo(let facts):
            try container.encode(facts, forKey: .workspaceInfo)
        case .rows:
            break
        case .creation(let facts, _):
            try container.encode(facts, forKey: .creation)
        case .change(let facts, _):
            try container.encode(facts, forKey: .change)
        }
    }
}
