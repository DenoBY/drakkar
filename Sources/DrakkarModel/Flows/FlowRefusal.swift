/// A line of a flow an agent did not take, in the agent's own words.
package struct FlowRefusal: Codable, Hashable, Sendable {
    /// The line's place in its flow, `codex/hooks/gate`; `nil` when the agent named none.
    package var line: String?
    package var answer: String

    package init(line: String?, answer: String) {
        self.line = line
        self.answer = answer
    }

    package var isOfHooks: Bool {
        guard let line else { return true }
        return FlowPlace.parse(line, agents: AgentKind.agents)?.place.kind != .subagent
    }
}
