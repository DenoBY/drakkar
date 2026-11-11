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

    package init(agentID: String, tool: String, arguments: [String: JSONValue]) {
        self.agentID = agentID
        self.tool = tool
        self.arguments = arguments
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
