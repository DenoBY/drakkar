import DrakkarModel
import DrakkarProtocol

/// A family of the agents' tools the engine answers, such as the backlog tools.
protocol ToolService: Sendable {
    /// The tools of the family.
    var names: Set<String> { get }

    /// Runs a tool of the family for the agent of a pane the engine placed.
    ///
    /// It runs on the caller's actor, the engine's: what the engine checked before the call still holds as it starts,
    /// and a read of the engine after an await of another actor is no hop.
    ///
    /// - Parameter call: The call.
    /// - Returns: The answer the agent reads.
    nonisolated(nonsending) func answer(_ call: AgentToolCall) async -> AgentToolAnswer
}

/// A call of an agent's tool, as a family sees it.
struct AgentToolCall: Sendable {
    /// The pane, the tool and its arguments.
    let params: AgentToolParams
    /// Where the engine placed the pane.
    let place: AgentWorkspace
    /// The client that asks, `nil` for the agent's own call to `/mcp`.
    let origin: String?
    /// The caller's agent as its call names it.
    let agent: AgentKind

    /// The answer to a pane the engine no longer knows: it was forgotten or retired meanwhile, or the engine is gone.
    var unknownPane: AgentToolAnswer {
        AgentToolAnswer(text: HostEngine.unknownPane(params.agentID), isError: true)
    }
}
