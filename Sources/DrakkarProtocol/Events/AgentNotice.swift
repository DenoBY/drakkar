import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a host tells of its agents on the `agents` topic, read from their hooks on the host's own machine.
///
/// The hooks never cross the network, their events do. The event's key is the agent: its pane, or its session when
/// the agent runs outside a pane.
package enum AgentNotice: Codable, Hashable, Sendable {
    /// Something the agent did.
    case event(AgentEvent)
    /// What the agent's status line reported: its model, context and limits.
    case usage(agentID: String?, AgentUsage)
}

/// The last a host knows of one agent: the `agents` topic's snapshot is a list of them.
package struct AgentRecord: Codable, Hashable, Sendable {
    /// The agent's pane, `nil` for an agent outside one.
    package var agentID: String?
    /// Its session.
    package var sessionID: String
    /// The status its last event put it in, `nil` before one did.
    package var status: AgentStatus?
    /// The last its status line reported.
    package var usage: AgentUsage?
    /// When the host last heard of it.
    package var at: Date

    package init(agentID: String?, sessionID: String, status: AgentStatus?, usage: AgentUsage?, at: Date) {
        self.agentID = agentID
        self.sessionID = sessionID
        self.status = status
        self.usage = usage
        self.at = at
    }

    /// The key of the agent's events.
    package var key: String { agentID ?? sessionID }
}
