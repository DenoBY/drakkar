package struct ToldAgentModels: Sendable, Hashable {
    package var models: [AgentModel]
    /// The one the user's settings of the agent choose, else the agent's own; `nil` when the program did not say.
    package var defaultModel: AgentModel?

    package init(models: [AgentModel], defaultModel: AgentModel? = nil) {
        self.models = models
        self.defaultModel = defaultModel
    }
}
