package struct AgentSession: Sendable, Hashable, Codable {
    package var agent: AgentKind
    package var id: String

    package init(agent: AgentKind, id: String) {
        self.agent = agent
        self.id = id
    }
}
