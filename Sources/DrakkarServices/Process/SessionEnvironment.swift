import DrakkarModel
import Foundation

/// The variables an agent's session sets for what it runs, as its adapter names them.
package struct SessionVariables: Sendable, Hashable {
    /// Whole names, such as `CLAUDECODE`.
    package var names: Set<String>
    /// The prefix of the rest, such as `CLAUDE_CODE_`.
    package var prefix: String
    /// Prefixed variables that are the user's own configuration, not session state, by their prefix.
    package var keptPrefixes: [String]
    /// Prefixed variables that are the user's own configuration, by name.
    package var keptNames: Set<String>

    package init(names: Set<String>, prefix: String, keptPrefixes: [String] = [], keptNames: Set<String> = []) {
        self.names = names
        self.prefix = prefix
        self.keptPrefixes = keptPrefixes
        self.keptNames = keptNames
    }

    /// True when `name` is one of the session's variables.
    package func contains(_ name: String) -> Bool {
        if names.contains(name) { return true }
        guard name.hasPrefix(prefix), !keptNames.contains(name) else { return false }
        return !keptPrefixes.contains { name.hasPrefix($0) }
    }
}

/// Tells variables that hold a secret by the convention of their names.
package enum SecretVariableName {
    private static let secretWords = [
        "TOKEN", "SECRET", "HEADERS", "PASSWORD", "PASSWD", "API_KEY", "APIKEY", "ACCESS_KEY", "CREDENTIAL",
    ]

    /// Returns whether the name of a variable marks it as holding a secret.
    package static func matches(_ name: String) -> Bool {
        let upper = name.uppercased()
        return upper.hasSuffix("_KEY") || secretWords.contains { upper.contains($0) }
    }
}

/// Removes from an environment what Drakkar inherits from the terminal it was started in.
///
/// Drakkar started from a terminal that runs an agent (`open` in a session) inherits that session's
/// variables (``AgentAdapters/sessionVariables``), which would change how the agents Drakkar starts behave.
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
            unsetenv(name)
        }
    }

    private static func isForeign(_ name: String) -> Bool {
        WorkspaceEnvironment.isWorkspaceVariable(name) || AgentAdapters.sessionVariables.contains { $0.contains(name) }
    }
}
