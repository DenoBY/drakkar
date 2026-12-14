import DrakkarModel

/// The params of `agent.tool`: a call of one of Drakkar's MCP tools by the agent of a pane, which the host answers.
///
/// The caller is the pane only (SEC-5): nothing in `arguments` says who calls.
package struct AgentToolParams: Codable, Hashable, Sendable {
    /// The pane, as `X-Drakkar-Agent` named it.
    package var agentID: String
    package var tool: String
    /// The `arguments` object as the agent sent it, unchecked.
    package var arguments: [String: JSONValue]
    /// What the asking window knows of an automation tool's call that the engine does not; `nil` from the agent's own
    /// call to `/mcp`.
    package var automation: AutomationToolFacts?

    package init(
        agentID: String,
        tool: String,
        arguments: [String: JSONValue],
        automation: AutomationToolFacts? = nil
    ) {
        self.agentID = agentID
        self.tool = tool
        self.arguments = arguments
        self.automation = automation
    }
}

/// What a client's window tells the engine of an agent's automation tool: the agent of its Scratch, which no host
/// places, the projects on its list, and the automations it shows on its other machines.
package struct AutomationToolFacts: Codable, Hashable, Sendable {
    /// Whether the caller is the agent of the window's Scratch: it reaches every automation of the machine and names a
    /// project by the list.
    package var inScratch: Bool
    /// The engine's machine as the window knows it, `nil` when it is the window's own Mac: the window keys the rows of
    /// another by machine, and leaves their change to the machine's own agents.
    package var machine: Machine?
    /// The projects on the window's list, in its order.
    package var projects: [ListedProject]
    /// The names of the automations the window shows on its other machines, which a new name must not take.
    package var takenNames: [String]

    /// A machine as the window knows it.
    package struct Machine: Codable, Hashable, Sendable {
        /// What the window keys the machine's rows by.
        package var id: String
        /// The name the user knows it by.
        package var name: String

        package init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    package init(inScratch: Bool, machine: Machine? = nil, projects: [ListedProject], takenNames: [String]) {
        self.inScratch = inScratch
        self.machine = machine
        self.projects = projects
        self.takenNames = takenNames
    }

    /// Where what the agent saves is written, as its answers say.
    package var savedOn: AutomationToolMachine {
        machine == nil ? .mac : .server
    }
}

/// The answer to `agent.tool`: what the agent reads, and what the call changed that a client tells the user.
package struct AgentToolAnswer: Codable, Hashable, Sendable {
    /// The tool's answer as the agent reads it.
    package var text: String
    package var isError: Bool
    /// What the call did to a project's backlog that the user is told of; `nil` for none.
    package var backlog: BacklogAgentChange?

    package init(text: String, isError: Bool = false, backlog: BacklogAgentChange? = nil) {
        self.text = text
        self.isError = isError
        self.backlog = backlog
    }

    /// The result the agent gets.
    package var result: MCPToolResult {
        MCPToolResult(text: text, isError: isError)
    }
}

/// Changes of one kind an agent made to a project's backlog with Drakkar's tools, which the user is told of.
package struct BacklogAgentChange: Codable, Hashable, Sendable {
    /// What the agent did.
    package enum Kind: String, Codable, Hashable, Sendable {
        /// `backlog_add`.
        case added
        /// `backlog_update` that put a task in Done.
        case done
        /// `backlog_delete`.
        case deleted
    }

    /// A task it did it to.
    package struct Item: Codable, Hashable, Sendable {
        /// The task as the change left it; a deleted one as it was.
        package var task: BacklogTask
        /// Where a deleted task stood in the backlog, for Undo; `nil` for the other changes.
        package var index: Int?

        package init(task: BacklogTask, index: Int? = nil) {
            self.task = task
            self.index = index
        }
    }

    /// The backlog's project: the root a folder of several repositories keeps it at, normalized.
    package var project: String
    /// The pane of the agent that did it.
    package var agentID: String
    package var kind: Kind
    package var items: [Item]

    package init(project: String, agentID: String, kind: Kind, items: [Item]) {
        self.project = project
        self.agentID = agentID
        self.kind = kind
        self.items = items
    }
}

extension RPCMethod where Params == AgentToolParams, Result == AgentToolAnswer {
    /// Runs one of Drakkar's MCP tools for the agent of a pane, as the host's `/mcp` does: this Mac's window asks it for
    /// the tools the host answers, and tells the user what changed.
    package static var agentTool: Self { Self("agent.tool", changesState: true) }
}
