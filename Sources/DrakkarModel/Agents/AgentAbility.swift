/// What of Drakkar an agent works with beyond a tab of this Mac, as its ``AgentDefinition/abilities`` tell.
package enum AgentAbility: Sendable, Hashable, CaseIterable {
    /// Answers in the Ask panel.
    case ask
    /// Runs in the Scratch window.
    case scratch
    /// Takes a task of the Inbox.
    case inbox
    /// Runs automations, without a terminal.
    case automations
    /// Runs what a flow keeps for this agent alone: its hooks, subagents and skills.
    case flows
    /// Runs in tabs and workspaces of servers.
    case servers
}

extension AgentKind {
    /// Whether the agent works with `ability`; one no definition describes has nothing it is known to lack.
    package func isAble(to ability: AgentAbility) -> Bool {
        definition?.abilities.contains(ability) ?? isAgent
    }

    /// The agents a user may pick for `ability`, in the order of ``agents``.
    package static func offered(for ability: AgentAbility) -> [AgentKind] {
        offered.filter { $0.isAble(to: ability) }
    }
}

extension [AgentKind] {
    /// The same agents, `first` before the others when it is one of them.
    package func leading(with first: AgentKind) -> [AgentKind] {
        contains(first) ? [first] + filter { $0 != first } : self
    }
}
