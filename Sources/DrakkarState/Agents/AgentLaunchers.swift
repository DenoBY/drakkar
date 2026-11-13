import DrakkarModel
import DrakkarServices

/// The launchers of every agent for one hook endpoint.
struct AgentLaunchers: Sendable {
    /// The secret the agents carry as `DRAKKAR_TOKEN`, and every process they start with them.
    let token: String
    let byAgent: [AgentKind: any AgentLauncher]
}
