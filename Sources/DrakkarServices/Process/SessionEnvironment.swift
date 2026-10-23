import DrakkarCore
import Foundation

/// Removes from an environment what Drakkar inherits from the terminal it was started in.
///
/// Drakkar started from a terminal that runs Claude Code (`open` in a session) inherits that
/// session's variables. Passed on, `CLAUDE_CODE_CHILD_SESSION` makes every `claude` Drakkar starts
/// switch transcript saving off. Started from a workspace's pane, it inherits that workspace's block of
/// ports, which a workspace without a block would share with it.
package enum SessionEnvironment {
    private static let markers: Set<String> = ["CLAUDECODE", "CLAUDE_PID"]
    private static let sessionPrefix = "CLAUDE_CODE_"
    /// `CLAUDE_CODE_*` variables that are the user's own configuration, not session state.
    private static let userPrefixes = ["CLAUDE_CODE_USE_"]
    private static let userNames: Set<String> = ["CLAUDE_CODE_OAUTH_TOKEN"]

    /// - Returns: `environment` without the variables of a foreign Claude Code session and a workspace's ports.
    package static func cleaned(_ environment: [String: String]) -> [String: String] {
        environment.filter { !isForeign($0.key) }
    }

    /// The running app's environment, cleaned.
    package static var current: [String: String] {
        cleaned(ProcessInfo.processInfo.environment)
    }

    /// Unsets the session variables and a workspace's ports in this process, so terminals libghostty
    /// spawns do not inherit them: libghostty only adds a pane's variables, it cannot remove one.
    package static func scrubProcess() {
        for name in ProcessInfo.processInfo.environment.keys where isForeign(name) {
            unsetenv(name)
        }
    }

    private static func isForeign(_ name: String) -> Bool {
        if markers.contains(name) || WorkspaceEnvironment.portNames.contains(name) { return true }
        guard name.hasPrefix(sessionPrefix), !userNames.contains(name) else { return false }
        return !userPrefixes.contains { name.hasPrefix($0) }
    }
}
