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

    /// Returns whether `name` is a workspace's variable or one of the variables of `sessions`, which a process
    /// started from a pane inherits and must not pass on.
    package static func isForeign(_ name: String, sessions: [SessionVariables]) -> Bool {
        WorkspaceEnvironment.isWorkspaceVariable(name) || sessions.contains { $0.contains(name) }
    }

    /// Returns `environment` without a workspace's variables and those of `sessions`.
    package static func cleaned(_ environment: [String: String], sessions: [SessionVariables]) -> [String: String] {
        environment.filter { !isForeign($0.key, sessions: sessions) }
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
        guard !isTokenLimit(upper) else { return false }
        return upper.hasSuffix("_KEY") || secretWords.contains { upper.contains($0) }
    }

    /// A limit counted in tokens, such as `MAX_THINKING_TOKENS` or `CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS`.
    private static func isTokenLimit(_ upper: String) -> Bool {
        let words = upper.split(separator: "_")
        return words.last == "TOKENS" && (words.contains("MAX") || words.contains("MIN"))
    }
}

/// Variables that describe the app's process, not the user's setup: the resolving shell's own state (`PWD`,
/// `OLDPWD`, `SHLVL`, `_`), a terminal the app does not have (`TERM*`, `COLORTERM`), and launchd's and
/// CoreFoundation's per-process values (`XPC_*`, `__CF*`).
package enum AppProcessVariables {
    /// Set for the shell that resolves the user's environment, so an rc file can skip slow or interactive parts.
    package static let resolving = "DRAKKAR_RESOLVING_ENVIRONMENT"
    /// Whole names.
    package static let names: Set<String> = ["PWD", "OLDPWD", "SHLVL", "_", "COLORTERM", resolving]
    /// Name prefixes.
    package static let prefixes = ["TERM", "XPC_", "__CF"]

    /// Returns whether `name` describes the app's process.
    package static func contains(_ name: String) -> Bool {
        names.contains(name) || prefixes.contains { name.hasPrefix($0) }
    }
}
