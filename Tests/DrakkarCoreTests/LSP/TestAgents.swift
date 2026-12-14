import DrakkarModel

/// A registry for the language server tests: all they read of an agent is where it keeps its own copies.
enum TestAgents {
    static let registry = AgentRegistry([
        AgentProfile(
            kind: .claude,
            files: AgentFileSet(agent: "claude", reader: "Claude Code", roots: [], neverCarried: []),
            worktrees: AgentWorktreeConvention(
                id: "claude",
                displayName: "Claude",
                pathRules: [.insideWorktree(".claude/worktrees")]
            ),
            capabilities: ClaudeAgent.capabilities
        )
    ])
}
