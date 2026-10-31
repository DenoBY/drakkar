import DrakkarCore
import Foundation

/// The agent adapters of this build: the one list a new adapter joins.
///
/// The composition root hands these to the stores and services; a service's default takes them too.
package enum AgentAdapters {
    /// What general code knows about each agent's files, copies and locks.
    package static let registry = AgentRegistry([ClaudeAgent.profile])

    /// The variables each agent's sessions set, which Drakkar drops from what it inherits.
    package static let sessionVariables = [ClaudeAgent.sessionVariables]

    /// Returns each agent's probe of the processes behind its locks and copies.
    ///
    /// - Parameters:
    ///   - claudeHome: Claude Code's folder.
    ///   - runner: Runner for the probes' commands.
    /// - Returns: The probes by agent.
    package static func copyProbes(
        claudeHome: ClaudeHome = ClaudeHome(),
        runner: any ProcessRunner = SystemProcessRunner()
    ) -> [AgentKind: any AgentCopyProbe] {
        [.claude: ClaudeCopyProbe(home: claudeHome, runner: runner)]
    }
}
