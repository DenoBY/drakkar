#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an agent runs by itself as it loads the text of a skill or a "when the task fits" rule.
///
/// Approvals ask Allow for a line whose text runs something as it loads, so what counts as such a
/// command comes from the agent's adapter, the only one that knows the agent's skill format.
package protocol FlowLoadCommands: Sendable {
    /// Returns every command the agent runs as it loads `text`, in order, as written.
    ///
    /// Whatever makes loading the text run something is always listed, so an empty result means
    /// it runs nothing.
    func loadCommands(in text: String) -> [String]
}

/// What any of several agents runs as it loads text: a flow is built for every agent, so a line runs
/// whatever any of them would run.
package struct AnyAgentLoadCommands: FlowLoadCommands {
    private let agents: [any FlowLoadCommands]

    package init(_ agents: [any FlowLoadCommands]) {
        self.agents = agents
    }

    /// Each agent's commands in turn, without those an earlier agent listed already.
    package func loadCommands(in text: String) -> [String] {
        var commands: [String] = []
        for agent in agents {
            let earlier = Set(commands)
            commands += agent.loadCommands(in: text).filter { !earlier.contains($0) }
        }
        return commands
    }
}
