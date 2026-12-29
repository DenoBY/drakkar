import DrakkarModel

package struct AgentSayParams: Codable, Hashable, Sendable {
    package var agentID: String
    package var text: String

    package init(agentID: String, text: String) {
        self.agentID = agentID
        self.text = text
    }
}

package struct AgentInterruptParams: Codable, Hashable, Sendable {
    package var agentID: String

    package init(agentID: String) {
        self.agentID = agentID
    }
}

package struct AgentInterruptAnswer: Codable, Hashable, Sendable {
    package var wasWorking: Bool

    package init(wasWorking: Bool) {
        self.wasWorking = wasWorking
    }
}

extension HostError.RefusalReason {
    package static let agentAsks = HostError.RefusalReason(rawValue: "agentAsks")
    package static let agentStarts = HostError.RefusalReason(rawValue: "agentStarts")
}

extension RPCMethod where Params == AgentSayParams, Result == AgentHandAnswer {
    package static var agentSay: Self { Self("agent.say", changesState: true) }
}

extension RPCMethod where Params == AgentInterruptParams, Result == AgentInterruptAnswer {
    package static var agentInterrupt: Self { Self("agent.interrupt", changesState: true) }
}
