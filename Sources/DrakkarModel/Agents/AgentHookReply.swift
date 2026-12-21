/// What the reply to an agent's hook may hold.
package enum AgentHookReply: Sendable, Hashable {
    /// Nothing: Drakkar watches and never decides.
    case empty
    /// Context for the session or subagent that starts (the event's ``AgentEvent/contextMoment``), or for the first
    /// prompt of a session that moved to this machine (``AgentContextMoment/prompt``).
    case context
    /// A check of a file edit against the agent's edit scope, which the host answers.
    case editCheck
}
