import DrakkarModel
import Foundation

/// A registry for Core's tests with the profile Claude Code's adapter gives: its files, copies and locks.
enum TestAgents {
    static let files = AgentFileSet(
        agent: "claude",
        reader: "Claude Code",
        roots: ["CLAUDE.md", ".claude", "CLAUDE.local.md"],
        folders: [".claude"],
        neverCarried: [
            ".claude/worktrees", ".claude/settings.local.json", ".claude/scheduled_tasks.lock",
            ".claude/scheduled_tasks.json", ".claude/routines/.state", ".claude/checkpoints", ".claude/mailbox",
            ".claude/agent-registry.json", ".claude/agent-memory-local", ".claude/first-run",
            ".claude/assistant-daemon-state.json",
        ]
    )

    static let worktrees = AgentWorktreeConvention(
        id: "claude",
        displayName: "Claude",
        pathRules: [.insideWorktree(".claude/worktrees")],
        gitdirMarkers: ["CLAUDE_BASE"],
        branchPrefixes: ["worktree-"],
        provingBranchPrefixes: ["worktree-agent-"],
        locksCopies: true,
        disposableNames: ["agent-a(?:[0-9a-f]{7}|[0-9a-f]{16})", "wf_.+", "bg-.+", "job-.+", "bridge-.+"],
        subagentCopies: copyNames
    )

    static let copyNames = SubagentCopyNames(agentPrefix: "agent-", workflowPrefix: "wf_")

    static let registry = AgentRegistry([
        AgentProfile(
            kind: .claude,
            files: files,
            worktrees: worktrees,
            capabilities: ClaudeAgent.capabilities,
            defaultCopy: [".claude/settings.local.json"],
            copyListFile: ".worktreeinclude",
            readLock: lock(reason:)
        )
    ])

    /// Reads `claude agent|session <name> (pid N[ start T])`, as the adapter does.
    static func lock(reason: String) -> AgentLock? {
        let pattern = #/claude (agent|session) (.{1,255}) \(pid (\d{1,10})(?: start (.{1,255}))?\)/#
        guard let match = reason.wholeMatch(of: pattern), let pid = Int(match.output.3) else { return nil }
        return AgentLock(
            agent: .claude,
            holder: match.output.1 == "agent" ? .subagent : .session,
            name: String(match.output.2),
            pid: pid,
            start: match.output.4.map(String.init)
        )
    }
}
