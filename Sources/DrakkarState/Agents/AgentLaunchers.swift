import DrakkarModel
import DrakkarServices

/// The launchers of every agent for one hook endpoint.
struct AgentLaunchers: Sendable {
    /// The endpoint the hook files were written for.
    let endpoint: HookEndpoint
    let byAgent: [AgentKind: any AgentLauncher]

    /// The secret the agents carry as `DRAKKAR_TOKEN`, and every process they start with them.
    var token: String { endpoint.token }
}

extension [AgentKind: any AgentLauncher] {
    func keepingOthers(of earlier: AgentLaunchers?) -> Self {
        merging(earlier?.byAgent ?? [:]) { own, _ in own }
    }
}
