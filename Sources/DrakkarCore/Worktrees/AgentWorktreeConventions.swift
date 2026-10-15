import Foundation

/// Where a coding agent puts its worktrees and what it leaves in their gitdir.
package struct AgentWorktreeConvention: Sendable, Hashable, Identifiable {
    /// A folder that holds an agent's worktrees.
    package enum PathRule: Sendable, Hashable {
        /// A folder inside any worktree of the repository, such as `.claude/worktrees`.
        case insideWorktree(String)
        /// A folder under the home directory, such as `.codex/worktrees`.
        case underHome(String)
        /// A folder next to the main checkout named after it plus a suffix, such as `<repo>.worktrees`.
        case besideRepository(suffix: String)
    }

    package var id: String
    package var displayName: String
    package var pathRules: [PathRule]
    /// Files or folders the agent creates in `.git/worktrees/<id>/`.
    package var gitdirMarkers: [String]
    /// Branch prefixes the agent uses: a hint for the UI, never proof of the owner on their own.
    package var branchPrefixes: [String]
    /// Regular expressions matching the whole folder name of a worktree the agent throws away itself.
    package var disposableNames: [String]

    package init(
        id: String,
        displayName: String,
        pathRules: [PathRule],
        gitdirMarkers: [String] = [],
        branchPrefixes: [String] = [],
        disposableNames: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.pathRules = pathRules
        self.gitdirMarkers = gitdirMarkers
        self.branchPrefixes = branchPrefixes
        self.disposableNames = disposableNames
    }

    /// Returns whether a worktree folder name is one the agent removes on its own when done.
    package func isDisposable(name: String) -> Bool {
        disposableNames.contains { pattern in
            // The patterns are constants below; one that does not compile simply matches nothing.
            (try? Regex(pattern)).flatMap { name.wholeMatch(of: $0) } != nil
        }
    }
}

/// The worktree conventions of the coding agents Drakkar recognises.
package enum AgentWorktreeConventions {
    /// Claude Code: `--worktree` sessions and subagent isolation.
    package static let claude = AgentWorktreeConvention(
        id: "claude",
        displayName: "Claude",
        pathRules: [.insideWorktree(".claude/worktrees")],
        gitdirMarkers: ["CLAUDE_BASE"],
        branchPrefixes: ["worktree-"],
        // Subagents (`agent-a` + 7 or 16 hex), workflows, background jobs and bridge sessions.
        disposableNames: [
            "agent-a(?:[0-9a-f]{7}|[0-9a-f]{16})", "wf_.+", "bg-.+", "job-.+", "bridge-.+",
        ]
    )

    /// Every known agent, in the order a path rule is tried.
    package static let all: [AgentWorktreeConvention] = [
        claude,
        AgentWorktreeConvention(
            id: "codex",
            displayName: "Codex",
            // `~/.codex/worktrees/<hash>/<repo>`.
            pathRules: [.underHome(".codex/worktrees")],
            gitdirMarkers: ["codex-thread.json"],
            branchPrefixes: ["codex/"]
        ),
        AgentWorktreeConvention(
            id: "copilot",
            displayName: "Copilot",
            pathRules: [.besideRepository(suffix: ".worktrees")],
            branchPrefixes: ["copilot/"]
        ),
        AgentWorktreeConvention(
            id: "gemini",
            displayName: "Gemini",
            pathRules: [.insideWorktree(".gemini/worktrees")]
        ),
        AgentWorktreeConvention(
            id: "cursor",
            displayName: "Cursor",
            pathRules: [.underHome(".cursor/worktrees")]
        ),
        AgentWorktreeConvention(
            id: "opencode",
            displayName: "OpenCode",
            pathRules: [.underHome(".local/share/opencode/worktree")],
            branchPrefixes: ["opencode/"]
        ),
        AgentWorktreeConvention(
            id: "paseo",
            displayName: "Paseo",
            pathRules: [],
            gitdirMarkers: ["paseo"]
        ),
    ]

    /// Returns the convention with the given id.
    package static func convention(id: String) -> AgentWorktreeConvention? {
        all.first { $0.id == id }
    }
}
