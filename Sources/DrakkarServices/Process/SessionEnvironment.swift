import DrakkarModel
import Foundation

/// Removes from an environment what Drakkar inherits from the terminal it was started in.
///
/// Drakkar started from a terminal that runs an agent (`open` in a session) inherits that session's
/// variables (``AgentDefinitions/sessionVariables``), which would change how the agents Drakkar starts behave.
/// Started from a workspace's pane, it inherits that workspace's variables, its name and block of ports
/// among them: libghostty and setup only add a workspace's own, so the main checkout, other worktrees and
/// workspaces without a block or a link would look like that one.
package enum SessionEnvironment {
    /// Removes a foreign agent session's and a workspace's variables from `environment`.
    ///
    /// - Parameter environment: The environment to clean.
    /// - Returns: `environment` without the variables of a foreign agent session and of a workspace.
    package static func cleaned(_ environment: [String: String]) -> [String: String] {
        environment.filter { !isForeign($0.key) }
    }

    /// The running app's environment, cleaned.
    package static var current: [String: String] {
        cleaned(ProcessInfo.processInfo.environment)
    }

    /// Unsets the session and workspace variables in this process, so terminals libghostty
    /// spawns do not inherit them: libghostty only adds a pane's variables, it cannot remove one.
    package static func scrubProcess() {
        for name in ProcessInfo.processInfo.environment.keys where isForeign(name) {
            // swiftlint:disable:next process_environment - at launch, before libghostty starts
            unsetenv(name)
        }
    }

    private static func isForeign(_ name: String) -> Bool {
        SessionVariables.isForeign(name, sessions: AgentDefinitions.known.sessionVariables)
    }
}
