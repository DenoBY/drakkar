import DrakkarModel

package struct AgentModelsParams: Codable, Hashable, Sendable {
    package var agent: AgentKind

    package init(agent: AgentKind) {
        self.agent = agent
    }
}

package struct AgentModelsAnswer: Codable, Hashable, Sendable {
    /// `nil` when the machine's program did not tell.
    package var models: [AgentModel]?

    package init(models: [AgentModel]?) {
        self.models = models
    }
}

extension RPCMethod where Params == AgentModelsParams, Result == AgentModelsAnswer {
    package static var agentModels: Self { Self("agent.models", changesState: false) }
}
