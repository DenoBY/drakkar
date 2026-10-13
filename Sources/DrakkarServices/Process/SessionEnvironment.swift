import Foundation

/// Removes the markers of a foreign Claude Code session from an environment.
///
/// Drakkar started from a terminal that runs Claude Code (`open` in a session) inherits that
/// session's variables. Passed on, `CLAUDE_CODE_CHILD_SESSION` makes every `claude` Drakkar starts
/// switch transcript saving off.
package enum SessionEnvironment {
    private static let markers: Set<String> = ["CLAUDECODE", "CLAUDE_PID"]
    private static let sessionPrefix = "CLAUDE_CODE_"
    /// `CLAUDE_CODE_*` variables that are the user's own configuration, not session state.
    private static let userPrefixes = ["CLAUDE_CODE_USE_"]
    private static let userNames: Set<String> = ["CLAUDE_CODE_OAUTH_TOKEN"]

    /// - Returns: `environment` without the variables of a foreign Claude Code session.
    package static func cleaned(_ environment: [String: String]) -> [String: String] {
        environment.filter { !isSessionVariable($0.key) }
    }

    /// The running app's environment, cleaned.
    package static var current: [String: String] {
        cleaned(ProcessInfo.processInfo.environment)
    }

    /// Unsets the session variables in this process, so terminals libghostty spawns do not inherit them.
    package static func scrubProcess() {
        for name in ProcessInfo.processInfo.environment.keys where isSessionVariable(name) {
            unsetenv(name)
        }
    }

    private static func isSessionVariable(_ name: String) -> Bool {
        if markers.contains(name) { return true }
        guard name.hasPrefix(sessionPrefix), !userNames.contains(name) else { return false }
        return !userPrefixes.contains { name.hasPrefix($0) }
    }
}
