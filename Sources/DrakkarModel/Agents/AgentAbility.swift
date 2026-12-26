/// What of Drakkar an agent works with beyond a tab of this Mac, as its ``AgentDefinition/abilities`` tell.
package enum AgentAbility: Sendable, Hashable, CaseIterable {
    case ask
    case scratch
    case inbox
    case automations
    /// Runs what a flow keeps for this agent alone: its hooks, subagents and skills.
    case flows
    /// Runs in the tabs and workspaces of a server, whose host installs it and signs it in.
    case servers
    /// Its sessions go with a workspace that moves to another machine.
    case moves
}

extension AgentKind {
    /// Whether the agent works with `ability`; one no definition describes has nothing it is known to lack.
    package func isAble(to ability: AgentAbility) -> Bool {
        definition?.abilities.contains(ability) ?? isAgent
    }

    /// Returns the offered agents that work with `ability`; on a server only those that run there.
    package static func offered(for ability: AgentAbility, onServer: Bool = false) -> [AgentKind] {
        offered.filter { $0.isAble(to: ability, onServer: onServer) }
    }

    package func isAble(to ability: AgentAbility, onServer: Bool) -> Bool {
        guard onServer, let definition else { return isAble(to: ability) }
        return definition.serverAbilities.contains(ability)
    }
}

extension [AgentKind] {
    package func leading(with first: AgentKind) -> [AgentKind] {
        contains(first) ? [first] + filter { $0 != first } : self
    }
}
