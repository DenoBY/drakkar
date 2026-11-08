import DrakkarModel
import Foundation

/// The agent adapters of this build: the one list a new adapter joins.
///
/// The composition root hands these to the stores and services; a service's default takes them too.
package enum AgentAdapters {
    /// What general code knows about each agent's files, copies and locks.
    package static let registry = AgentRegistry([ClaudeAgent.profile])

    /// The variables each agent's sessions set, which Drakkar drops from what it inherits.
    package static let sessionVariables = [ClaudeAgent.sessionVariables]

    /// The commands each agent puts in Drakkar's shells, whose runs report to their pane.
    package static let shellCommands = [ClaudeShim.command]

    /// How the hook server reads each agent's hooks.
    package static let hookDialects = AgentHookDialects([.claude: ClaudeHookDialect()])

    /// The words every agent reserves for the skills and agents of its plugins, which no flow name may start
    /// with.
    package static let reservedFlowNames = ClaudeFlowDialect.reservedNames

    /// What every agent runs by itself as it loads a skill's text, which approvals ask Allow for.
    package static let flowLoadCommands: any FlowLoadCommands = AnyAgentLoadCommands([ClaudeFlowDialect()])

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
