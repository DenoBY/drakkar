#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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

/// What reading an agent's hook told: its events, in order, what the reply to it may hold, and the reply the host
/// wrote itself.
package struct AgentHookReading: Sendable, Hashable {
    package var events: [AgentEvent]
    package var reply: AgentHookReply
    /// The agent's JSON output the host answered with, such as a refusal of a file edit; `nil` for none.
    package var output: Data?

    package init(events: [AgentEvent], reply: AgentHookReply = .empty, output: Data? = nil) {
        self.events = events
        self.reply = reply
        self.output = output
    }
}
