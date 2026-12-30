import DrakkarModel

package struct AgentSayParams: Codable, Hashable, Sendable {
    package var agentID: String
    package var text: String

    package init(agentID: String, text: String) {
        self.agentID = agentID
        self.text = text
    }
}

package struct AgentModelParams: Codable, Hashable, Sendable {
    package var agentID: String
    package var model: String

    package init(agentID: String, model: String) {
        self.agentID = agentID
        self.model = model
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

package struct AgentQueueSendParams: Codable, Hashable, Sendable {
    package var agentID: String

    package init(agentID: String) {
        self.agentID = agentID
    }
}

package struct AgentQueueSendAnswer: Codable, Hashable, Sendable {
    package var isSent: Bool

    package init(isSent: Bool) {
        self.isSent = isSent
    }
}

package struct AgentCloseParams: Codable, Hashable, Sendable {
    package var agentID: String
    /// Whether the user agreed to stop an agent that works or waits; without it such a one stays, `busy(agentRunning)`.
    package var stopsWork: Bool

    package init(agentID: String, stopsWork: Bool) {
        self.agentID = agentID
        self.stopsWork = stopsWork
    }
}

extension HostError.RefusalReason {
    /// The window of this Mac, which alone does it, does not answer.
    package static let windowGone = HostError.RefusalReason(rawValue: "windowGone")
    package static let emptyName = HostError.RefusalReason(rawValue: "emptyName")
    package static let agentAsks = HostError.RefusalReason(rawValue: "agentAsks")
    package static let notSentNow = HostError.RefusalReason(rawValue: "notSentNow")
    package static let agentStarts = HostError.RefusalReason(rawValue: "agentStarts")
}

extension RPCMethod where Params == AgentSayParams, Result == AgentHandAnswer {
    package static var agentSay: Self { Self("agent.say", changesState: true) }
}

extension RPCMethod where Params == AgentModelParams, Result == Empty {
    package static var agentModelSet: Self { Self("agent.model.set", changesState: true) }
}

extension RPCMethod where Params == AgentInterruptParams, Result == AgentInterruptAnswer {
    package static var agentInterrupt: Self { Self("agent.interrupt", changesState: true) }
}

extension RPCMethod where Params == AgentQueueSendParams, Result == AgentQueueSendAnswer {
    package static var agentQueueSend: Self { Self("agent.queue.send", changesState: true) }
}

extension RPCMethod where Params == AgentCloseParams, Result == Empty {
    package static var agentClose: Self { Self("agent.close", changesState: true) }
}
