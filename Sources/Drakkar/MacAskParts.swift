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
    ///   - claude: Claude Code's folder this Mac's host reads sessions from, whose transcripts of a copy a question's
    ///     agent reads.
    ///   - claudeLocator: Finds the claude a question runs, over the runner it is given.
    /// - Returns: The parts, for the engine's `ask`.
    static func make(
        settings: @escaping @Sendable () async -> Settings,
        proxyKeychain: any KeychainStore,
        claude: ClaudeFolders,
        claudeLocator: (any ProcessRunner) -> any AgentLocator
    ) -> AskParts {
        let processes = SystemProcessRunner()
        let locator = claudeLocator(processes)
        return AskParts(
            agents: [
                .claude: ClaudeHeadlessRunner(
                    runner: processes,
                    proxy: { await MacAgentProxy.proxy(settings: settings(), keychain: proxyKeychain) },
                    sessionFolders: claude,
                    locate: { await locator.locate(configuredPath: $0) }
                )
            ],
            environment: { SessionEnvironment.current },
            agentPrograms: { await settings().agentPaths }
        )
    }
}
