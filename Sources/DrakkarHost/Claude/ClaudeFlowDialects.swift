import DrakkarModel

extension FlowChecks {
    /// How each agent a host runs flows for asks a line's check, by kind; an agent not here gets no answer.
    static let dialects: [AgentKind: any FlowDialect] = [.claude: ClaudeFlowDialect()]

    /// The words no name of a line or set may start with, those of every agent the host runs flows for.
    static let reservedNames = AgentKind.agents.flatMap { dialects[$0]?.reservedNames ?? [] }
}
