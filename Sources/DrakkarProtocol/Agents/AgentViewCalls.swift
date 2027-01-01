/// The params of `agent.view`: what a client shows of the pane of an agent, told whole each time it changes and after
/// each connection.
package struct AgentViewParams: Codable, Hashable, Sendable {
    package var agentID: String
    /// Whether the user has the pane in front of them at this client: the host forgets it with the client's connection.
    ///
    /// Told of an Inbox session alone; `false` of any other pane tells nothing.
    package var isInSight: Bool
    /// Whether the user typed or pasted text into the pane that no prompt sent yet: it outlives the connection.
    package var hasUnsentText: Bool

    package init(agentID: String, isInSight: Bool = false, hasUnsentText: Bool = false) {
        self.agentID = agentID
        self.isInSight = isInSight
        self.hasUnsentText = hasUnsentText
    }
}

extension RPCMethod where Params == AgentViewParams, Result == Empty {
    package static var agentView: Self { Self("agent.view", changesState: false) }
}

package struct AgentIdleEndParams: Codable, Hashable, Sendable {
    package var agentID: String

    package init(agentID: String) {
        self.agentID = agentID
    }
}

package struct AgentIdleEndAnswer: Codable, Hashable, Sendable {
    package var isIdleEnd: Bool

    package init(isIdleEnd: Bool) {
        self.isIdleEnd = isIdleEnd
    }
}

extension RPCMethod where Params == AgentIdleEndParams, Result == AgentIdleEndAnswer {
    /// Asks whether the host ended the agent of a pane itself (``AgentTurnFact/idleLapsed(isEnded:)``), which its
    /// terminal's end may tell the client before the fact does; the host knows until the client forgets the pane.
    package static var agentIdleEnd: Self { Self("agent.idleEnd", changesState: false) }
}
