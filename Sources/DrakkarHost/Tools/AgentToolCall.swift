import DrakkarModel
import DrakkarProtocol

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
        AgentToolAnswer(text: DrakkarMCPTools.noPane(params.agentID), isError: true)
    }
}
