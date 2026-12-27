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
    /// See ``ToldAgentModels/defaultModel``; `nil` from a host of an earlier version too.
    package var defaultModel: AgentModel?

    package init(_ told: ToldAgentModels?) {
        models = told?.models
        defaultModel = told?.defaultModel
    }
}

extension HostClient {
    /// The models `agent` offers on the machine to pick from; `nil` when it does not tell, or its host is older.
    package func models(of agent: AgentKind) async -> ToldAgentModels? {
        guard let answer = try? await call(.agentModels, AgentModelsParams(agent: agent)), let models = answer.models
        else { return nil }
        return ToldAgentModels(models: models, defaultModel: answer.defaultModel)
    }
}

extension RPCMethod where Params == AgentModelsParams, Result == AgentModelsAnswer {
    package static var agentModels: Self { Self("agent.models", changesState: false) }
}
