import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import Foundation

/// What this Mac's host answers questions about its copies' code with.
enum MacAskParts {
    /// The parts; a question starts from the user's shell environment, with This Mac's proxy.
    ///
    /// - Parameters:
    ///   - settings: The user's settings, read afresh.
    ///   - proxyKeychain: The passwords of the proxies, for This Mac's that a question's agent starts with.
    ///   - agents: The agents that answer.
    /// - Returns: The parts, for the engine's `ask`.
    static func make(
        settings: @escaping @Sendable () async -> Settings,
        proxyKeychain: any KeychainStore,
        agents: [AgentKind: any AgentParts]
    ) -> AskParts {
        let processes = SystemProcessRunner()
        return AskParts(
            agents: agents.compactMapValues { parts in
                parts.askRunner(processes) {
                    await MacAgentProxy.proxy(settings: settings(), keychain: proxyKeychain)
                }
            },
            environment: { SessionEnvironment.current },
            agentPrograms: { await settings().agentPaths }
        )
    }
}
