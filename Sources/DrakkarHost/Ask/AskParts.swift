import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a host answers questions about its copies' code with (`ask.*`).
package struct AskParts: Sendable {
    /// The agents that answer, by kind.
    package var agents: [AgentKind: any AgentAskRunning]
    /// The user's environment a question's agent starts from, read at each question.
    package var environment: @Sendable () async -> [String: String]
    /// The path of each agent's program from Settings, read at each question.
    package var agentPrograms: @Sendable () async -> [AgentKind: String]
    /// Time between the stop of a question and the kill of its agent's program.
    package var stopGrace: Duration
    /// How long after the kill a stopped question's program may take to be gone before the stop fails.
    package var killWait: Duration

    package init(
        agents: [AgentKind: any AgentAskRunning],
        environment: @escaping @Sendable () async -> [String: String],
        agentPrograms: @escaping @Sendable () async -> [AgentKind: String] = { [:] },
        stopGrace: Duration = .seconds(2),
        killWait: Duration = .seconds(2)
    ) {
        self.agents = agents
        self.environment = environment
        self.agentPrograms = agentPrograms
        self.stopGrace = stopGrace
        self.killWait = killWait
    }
}
