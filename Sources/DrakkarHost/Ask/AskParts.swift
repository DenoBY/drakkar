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

    package init(
        agents: [AgentKind: any AgentAskRunning],
        environment: @escaping @Sendable () async -> [String: String],
        agentPrograms: @escaping @Sendable () async -> [AgentKind: String] = { [:] },
        stopGrace: Duration = .seconds(2)
    ) {
        self.agents = agents
        self.environment = environment
        self.agentPrograms = agentPrograms
        self.stopGrace = stopGrace
    }
}

/// Keeps the text of the machine's agents' past sessions in a copy, which a question's agent searches for why the code
/// is the way it is.
protocol AgentSessionHistory: Sendable {
    /// Brings `folder` up to the sessions that ran in `copy`: a file per session, 0600, without the sessions of
    /// `excluding` and those without a terminal; the file of a session that is gone goes too.
    func refresh(copy: URL, into folder: URL, excluding: Set<String>) async

    /// Forgets what it keeps for `folder`, which goes.
    func forget(_ folder: URL) async
}
