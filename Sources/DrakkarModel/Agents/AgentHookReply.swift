/// What the reply to an agent's hook may hold.
package enum AgentHookReply: Sendable, Hashable {
    /// Nothing: Drakkar watches and never decides.
    case empty
    /// Context for the session or subagent that starts (the event's ``AgentEvent/contextMoment``).
    case context
    /// A refusal of a file edit outside the agent's edit scope.
    case editCheck
}

/// What reading an agent's hook told: its events, in order, and what the reply to it may hold.
package struct AgentHookReading: Sendable, Hashable {
    package var events: [AgentEvent]
    package var reply: AgentHookReply

    package init(events: [AgentEvent], reply: AgentHookReply = .empty) {
        self.events = events
        self.reply = reply
    }
}
