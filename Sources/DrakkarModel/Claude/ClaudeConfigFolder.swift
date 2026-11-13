/// Where Claude Code keeps its own folder, as the Mac and every host find it.
package enum ClaudeConfigFolder {
    /// The folder Claude Code uses with `environment`: `CLAUDE_CONFIG_DIR`, `~/` in it meaning `home`, else `.claude` in
    /// `home`; a relative `CLAUDE_CONFIG_DIR` counts as unset.
    ///
    /// - Parameters:
    ///   - environment: The environment Claude Code runs with.
    ///   - home: The user's home folder, without a trailing `/`.
    /// - Returns: The folder's path.
    package static func path(environment: [String: String], home: String) -> String {
        configured(environment: environment, home: home) ?? home + "/.claude"
    }

    /// `CLAUDE_CONFIG_DIR` as a path, `~/` in it meaning `home`; `nil` when it is unset or relative.
    package static func configured(environment: [String: String], home: String) -> String? {
        guard let value = environment["CLAUDE_CONFIG_DIR"] else { return nil }
        let path = value == "~" || value.hasPrefix("~/") ? home + value.dropFirst() : value
        return path.hasPrefix("/") ? path : nil
    }
}
