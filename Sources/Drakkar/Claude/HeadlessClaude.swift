import DrakkarHost
import DrakkarModel
import DrakkarServices
import Foundation

/// How a headless run of this Mac (a question of Ask, an automation) finds claude.
struct HeadlessClaude {
    /// Finds it over the run's process runner.
    let locator: (any ProcessRunner) -> any AgentLocator
    /// Whether the run's `PATH` goes before ``locator`` when Settings name no claude.
    let searchesPath: Bool

    /// As for the user: their interactive shell may know a claude their login shell does not.
    static let user = HeadlessClaude(locator: { LoginShellAgentLocator.claude(runner: $0) }, searchesPath: true)

    /// As for the user, but a background program a scenario's app started takes the scenario's stand-in, which
    /// `DRAKKAR_FAKE_CLAUDE` names in the environment it inherited.
    static func background(environment: [String: String]) -> HeadlessClaude {
        #if DEBUG
            if environment["DRAKKAR_HARNESS"] == ScenarioRun.harness, let path = environment["DRAKKAR_FAKE_CLAUDE"] {
                return HeadlessClaude(
                    locator: { _ in HarnessLocator(claude: URL(filePath: path)) },
                    searchesPath: false
                )
            }
        #endif
        return .user
    }

    /// The runner of Claude Code's headless runs.
    func runner(
        _ processes: any ProcessRunner,
        proxy: @escaping @Sendable () async -> AgentProxy?,
        sessionFolders: ClaudeFolders? = nil
    ) -> ClaudeHeadlessRunner {
        let locator = locator(processes)
        return ClaudeHeadlessRunner(
            runner: processes,
            proxy: proxy,
            sessionFolders: sessionFolders,
            locate: { await locator.locate(configuredPath: $0) },
            searchesPath: searchesPath
        )
    }
}
