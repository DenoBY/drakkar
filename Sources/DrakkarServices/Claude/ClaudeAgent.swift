import DrakkarModel
import Foundation

/// What Claude Code's adapter tells general code: its files, where its copies go, how it locks them and
/// the variables of its sessions.
package enum ClaudeAgent {
    /// Claude Code's files: `CLAUDE.md`, `.claude/` and `CLAUDE.local.md`, without the per-workspace
    /// `settings.local.json` and the runtime state Claude Code keeps there.
    ///
    /// That state is what Claude Code 2.1.302 adds to `info/exclude` under `# claude-code-runtime`
    /// (its worktrees, `/loop`'s scheduled tasks, checkpoints…): a workspace's own, never an edit; an
    /// agent copy, linked, shares its parent's.
    package static let files = AgentFileSet(
        agent: AgentKind.claude.rawValue,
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

    /// Claude Code's copies: `--worktree` sessions and subagent isolation.
    package static let worktrees = AgentWorktreeConvention(
        id: AgentKind.claude.rawValue,
        displayName: "Claude",
        pathRules: [.insideWorktree(".claude/worktrees")],
        gitdirMarkers: [baseFileName],
        branchPrefixes: ["worktree-"],
        // `worktree-` is generic; only `worktree-agent-` is proof without a copy.
        provingBranchPrefixes: ["worktree-agent-"],
        locksCopies: true,
        // Subagents (`agent-a` + 7 or 16 hex), workflows, background jobs and bridge sessions.
        disposableNames: [
            "agent-a(?:[0-9a-f]{7}|[0-9a-f]{16})", "wf_.+", "bg-.+", "job-.+", "bridge-.+",
        ],
        subagentCopies: subagentCopies
    )

    /// The names Claude Code gives the copies `WorktreeCreate` asks for: `agent-<agent_id>` for a subagent,
    /// `wf_<run id>-<n>` for a workflow's agent (`isolation: "worktree"`), which says nothing of the agent's
    /// id.
    package static let subagentCopies = SubagentCopyNames(agentPrefix: "agent-", workflowPrefix: "wf_")

    /// Claude Code's list of ignored files to copy into the worktrees it makes, relative to the repository
    /// root, in gitignore syntax.
    package static let copyListFile = ".worktreeinclude"

    /// The file in a copy's gitdir where Claude Code writes the commit it made the copy from.
    static let baseFileName = "CLAUDE_BASE"

    /// What a workspace copies by default: its own `settings.local.json`, which a synced `.claude` never
    /// carries.
    package static let defaultCopy = [".claude/settings.local.json"]

    /// The profile general code reads.
    package static let profile = AgentProfile(
        kind: .claude,
        files: files,
        worktrees: worktrees,
        defaultCopy: defaultCopy,
        copyListFile: copyListFile,
        readLock: lock(reason:),
        program: AgentProgram(
            resumeCommand: "claude --resume",
            sessionsFolder: "~/.claude/projects",
            folderRules: "CLAUDE.md and .claude/skills",
            statusLineSettings: "~/.claude/settings.json"
        )
    )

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

    /// Reads a lock Claude Code took while its process runs; `nil` for any other reason.
    ///
    /// Claude Code writes `claude agent <name> (pid 123 start <lstart>)` and the session form; `start`
    /// lets a reused pid be told apart from the process that took the lock.
    static func lock(reason: String) -> AgentLock? {
        let claudeLock = #/claude (agent|session) (.{1,255}) \(pid (\d{1,10})(?: start (.{1,255}))?\)/#
        guard let match = reason.wholeMatch(of: claudeLock), let pid = Int(match.output.3) else { return nil }
        return AgentLock(
            agent: .claude,
            holder: match.output.1 == "agent" ? .subagent : .session,
            name: String(match.output.2),
            pid: pid,
            start: match.output.4.map(String.init)
        )
    }
}
