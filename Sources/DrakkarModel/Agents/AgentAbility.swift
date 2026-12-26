/// What of Drakkar an agent works with beyond a tab of this Mac, as its ``AgentDefinition/abilities`` tell.
package enum AgentAbility: Sendable, Hashable, CaseIterable {
    case ask
    case scratch
    case inbox
    case automations
    /// Runs what a flow keeps for this agent alone: its hooks, subagents and skills.
    case flows
    case servers
}

extension AgentKind {
    /// Whether the agent works with `ability`; one no definition describes has nothing it is known to lack.
    package func isAble(to ability: AgentAbility) -> Bool {
        definition?.abilities.contains(ability) ?? isAgent
    }

    package static func offered(for ability: AgentAbility) -> [AgentKind] {
        offered.filter { $0.isAble(to: ability) }
    }
}

extension [AgentKind] {
    package func leading(with first: AgentKind) -> [AgentKind] {
        contains(first) ? [first] + filter { $0 != first } : self
    }
}
