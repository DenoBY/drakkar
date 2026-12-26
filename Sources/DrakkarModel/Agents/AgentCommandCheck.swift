#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Holds the commands of a run to those its automation turned on, for an agent with no setting for them.
package protocol AgentCommandGate: Sendable {
    func refusal(ofCall input: Data) -> String?
}

/// The command line that answers for a check: it reads the call from stdin and refuses it with status 2, the reason in
/// stderr.
package typealias AgentCommandChecking = @Sendable (_ check: AgentCommandCheck) -> [String]

package struct AgentCommandCheck: Sendable, Hashable {
    private static let agentOption = "--agent"

    /// `nil` for a run that an earlier Drakkar started: its hook names no agent.
    private let agent: String?
    private let allowed: [String]

    package init(agent: AgentKind, allowed: [String]) {
        self.agent = agent.rawValue
        self.allowed = allowed
    }

    package init(arguments: [String]) {
        guard arguments.first == Self.agentOption else {
            agent = nil
            allowed = arguments
            return
        }
        agent = arguments.dropFirst().first ?? ""
        allowed = Array(arguments.dropFirst(2))
    }

    package var arguments: [String] { (agent.map { [Self.agentOption, $0] } ?? []) + allowed }

    package func refusal(ofCall input: Data, among agents: AgentDefinitions = .known) -> String? {
        let gates = asked(of: agents).compactMap { $0.commandGate(allowed: allowed) }
        guard !gates.isEmpty else { return "Drakkar has no check of this agent's commands." }
        return gates.lazy.compactMap { $0.refusal(ofCall: input) }.first
    }

    private func asked(of agents: AgentDefinitions) -> [any AgentDefinition] {
        guard let agent else { return agents.all }
        return AgentKind(rawValue: agent).flatMap { agents[$0] }.map { [$0] } ?? []
    }
}
