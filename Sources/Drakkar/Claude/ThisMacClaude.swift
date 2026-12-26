import DrakkarModel
import DrakkarServices
import Foundation

/// The claude this Mac's agents start, one for every part that asks it: new agent tabs, a move of a workspace and a
/// server's setup compare the same program, and an update that one of them makes is found by all.
nonisolated struct ThisMacClaude: Sendable {
    /// Finds it: a scenario's stand-in, else the user's.
    let locator: any AgentLocator
    /// Runs it.
    let runner: SystemProcessRunner
    /// The environment this Mac's agents start with.
    let agentEnvironment: [String: String]

    @MainActor init(environment: LaunchEnvironment, runner: SystemProcessRunner = SystemProcessRunner()) {
        locator = environment.claudeLocator(runner: runner)
        self.runner = runner
        agentEnvironment = ProcessInfo.processInfo.environment
    }

    /// The claude of `configuredPath` from Settings, `nil` for the one the lookup finds, run through `proxy`.
    func installation(configuredPath: String?, proxy: AgentProxy?) -> ClaudeInstallation {
        ClaudeInstallation(
            locator: locator,
            configuredPath: configuredPath,
            runner: runner,
            environment: agentEnvironment,
            proxy: proxy
        )
    }
}
