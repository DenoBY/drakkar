import DrakkarHost
import DrakkarModel
import DrakkarServices
import Foundation

extension LaunchEnvironment {
    /// Claude Code's folder as this Mac's host finds it: the sandbox's, else by `CLAUDE_CONFIG_DIR` as a server's
    /// host does.
    var claudeFolders: ClaudeFolders {
        homes?.claude ?? ClaudeFolders(environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
    }

    /// Finds the claude new agent tabs run.
    func claudeLocator(runner: any ProcessRunner) -> any AgentLocator {
        #if DEBUG
            if let fakeClaude = standIns[.claude] { return HarnessLocator(claude: fakeClaude) }
        #endif
        return LoginShellAgentLocator.claude(runner: runner)
    }

    /// How this launch's headless runs find claude: a scenario's stand-in before any claude in `PATH`.
    var headlessClaude: HeadlessClaude {
        #if DEBUG
            if let fakeClaude = standIns[.claude] {
                return HeadlessClaude(locator: { _ in HarnessLocator(claude: fakeClaude) }, searchesPath: false)
            }
        #endif
        return .user
    }
}
