#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an agent runs or allows by itself as it loads a skill's or a subagent's file.
///
/// Approvals ask Allow for a line whose file runs something, so what counts as such comes from the agent's adapter, the
/// only one that knows the agent's format.
package protocol FlowLoadCommands: Sendable {
    /// Returns every command the agent runs as it loads `text`, in order, as written.
    func loadCommands(in text: String) -> [String]

    /// Returns everything the agent runs or allows as it loads `line`, a skill or a subagent, in order; nothing for a line
    /// in the folder of another agent.
    ///
    /// Whatever may make a file run something is always listed, a header key the adapter does not know too, so an empty
    /// result means the line runs nothing. The executable files of its folder are not listed.
    func runs(of line: FlowLine) -> [String]
}

/// What any of several agents runs as it loads a file: a flow is built for every agent, so a line runs whatever any of
/// them would run.
package struct AnyAgentLoadCommands: FlowLoadCommands {
    private let agents: [any FlowLoadCommands]

    package init(_ agents: [any FlowLoadCommands]) {
        self.agents = agents
    }

    package func loadCommands(in text: String) -> [String] {
        merged { $0.loadCommands(in: text) }
    }

    package func runs(of line: FlowLine) -> [String] {
        merged { $0.runs(of: line) }
    }

    /// Each agent's in turn, without those an earlier agent listed already.
    private func merged(_ listed: (any FlowLoadCommands) -> [String]) -> [String] {
        var all: [String] = []
        for agent in agents {
            let earlier = Set(all)
            all += listed(agent).filter { !earlier.contains($0) }
        }
        return all
    }
}
