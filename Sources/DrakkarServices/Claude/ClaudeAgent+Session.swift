import DrakkarModel

extension ClaudeAgent {
    /// The variables a Claude Code session sets for what it runs, which Drakkar drops from what it
    /// inherits: passed on, `CLAUDE_CODE_CHILD_SESSION` makes every `claude` Drakkar starts switch
    /// transcript saving off.
    package static let sessionVariables = SessionVariables(
        names: ["CLAUDECODE", "CLAUDE_PID"],
        prefix: "CLAUDE_CODE_",
        // The user's own configuration, not session state.
        keptPrefixes: ["CLAUDE_CODE_USE_"],
        keptNames: ["CLAUDE_CODE_OAUTH_TOKEN"]
    )
}
