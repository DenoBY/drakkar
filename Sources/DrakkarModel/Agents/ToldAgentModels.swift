package struct ToldAgentModels: Sendable, Hashable {
    package var models: [AgentModel]
    /// The one a new run without a terminal goes to when it names none; `nil` when the program did not say.
    package var defaultModel: AgentModel?

    package init(models: [AgentModel], defaultModel: AgentModel? = nil) {
        self.models = models
        self.defaultModel = defaultModel
    }
}
