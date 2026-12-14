#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Claude Code's adapter tells general code, on the Mac and on a server's host alike: its files, where its
/// copies go, how it locks them and the variables of its sessions.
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
        gitdirMarkers: [ClaudeCopyFiles.base],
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

    /// The names Claude Code gives the copies `WorktreeCreate` asks for (``SubagentCopyNames/claude``).
    package static let subagentCopies = SubagentCopyNames.claude

    /// Claude Code's list of ignored files to copy into the worktrees it makes, relative to the repository
    /// root, in gitignore syntax.
    package static let copyListFile = ".worktreeinclude"

    /// What a workspace copies by default: its own `settings.local.json`, which a synced `.claude` never
    /// carries.
    package static let defaultCopy = [".claude/settings.local.json"]

    /// `.claude`: what lies directly in it may be the same on every machine, `skills/` offered first; its
    /// `settings.local.json`, the copies in `worktrees/` and the runtime state Claude Code keeps there (``files``,
    /// `neverCarried`) are each machine's own.
    package static let settingsFolder = AgentSettingsFolder(
        path: ".claude",
        leading: ["skills", "agents", "commands"],
        machineOwn: Set(
            files.neverCarried.compactMap { path in
                let name = path.dropFirst(".claude/".count)
                return path.hasPrefix(".claude/") && !name.contains("/") ? String(name) : nil
            }
        ).union(files.ignoredNames),
        ownNotes: ["settings.local.json": "its permissions and paths", "worktrees": "the agents' copies"],
        agent: files.agent,
        reader: files.reader
    )

    /// What Claude Code can do: it posts its events over HTTP, and runs everything Drakkar asks of an agent.
    package static let capabilities = AgentCapabilities(
        hookTransport: .http,
        statusLine: true,
        flowPlugins: true,
        headless: true,
        ask: true,
        installsOnServer: true
    )

    /// The profile general code reads.
    package static let profile = AgentProfile(
        kind: .claude,
        files: files,
        worktrees: worktrees,
        capabilities: capabilities,
        defaultCopy: defaultCopy,
        settingsFolder: settingsFolder,
        copyListFile: copyListFile,
        readLock: lock(reason:),
        program: AgentProgram(
            resumeCommand: "claude --resume",
            sessionsFolder: "~/.claude/projects",
            folderRules: "CLAUDE.md and .claude/skills"
        )
    )

    /// Reads a lock Claude Code took while its process runs; `nil` for any other reason.
    ///
    /// Claude Code writes `claude agent <name> (pid 123 start <lstart>)` and the session form; `start`
    /// lets a reused pid be told apart from the process that took the lock.
    package static func lock(reason: String) -> AgentLock? {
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
