/// Gives the plain secrets the agent of a pane starts with, to a process of that pane only.
package struct AgentEnvironmentProvider: Sendable {
    /// The process session of the terminal of the pane `agentID`; `nil` without a running terminal, which gives
    /// no secrets.
    package var paneSession: @Sendable (_ agentID: String) async -> Int32?
    /// The secrets of the agent in the pane `agentID`, by variable.
    package var secrets: @Sendable (_ agentID: String) async -> [String: String]

    package init(
        paneSession: @escaping @Sendable (_ agentID: String) async -> Int32?,
        secrets: @escaping @Sendable (_ agentID: String) async -> [String: String]
    ) {
        self.paneSession = paneSession
        self.secrets = secrets
    }
}
