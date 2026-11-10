import DrakkarModel

extension FlowChecks {
    /// How each agent a host runs flows for asks a line's check, by kind; an agent not here gets no answer.
    static let dialects: [AgentKind: any FlowCheckDialect] = [.claude: ClaudeFlowChecks()]
}
