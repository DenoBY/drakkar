#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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
    /// Branch prefixes that prove a branch is the agent's without a copy checking it out: `branchPrefixes`
    /// unless one of those is generic, such as Claude Code's `worktree-`.
    package var provingBranchPrefixes: [String]
    /// True when the agent locks each copy while it works there, so a copy without its lock was released.
    package var locksCopies: Bool
    /// Regular expressions matching the whole folder name of a worktree the agent throws away itself.
    package var disposableNames: [String]
    /// How the agent names the copies Drakkar's hook makes for its subagents; `nil` for an agent that asks
    /// for none.
    package var subagentCopies: SubagentCopyNames?

    package init(
        id: String,
        displayName: String,
        pathRules: [PathRule],
        gitdirMarkers: [String] = [],
        branchPrefixes: [String] = [],
        provingBranchPrefixes: [String]? = nil,
        locksCopies: Bool = false,
        disposableNames: [String] = [],
        subagentCopies: SubagentCopyNames? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.pathRules = pathRules
        self.gitdirMarkers = gitdirMarkers
        self.branchPrefixes = branchPrefixes
        self.provingBranchPrefixes = provingBranchPrefixes ?? branchPrefixes
        self.locksCopies = locksCopies
        self.disposableNames = disposableNames
        self.subagentCopies = subagentCopies
    }

    /// Returns whether a worktree folder name is one the agent removes on its own when done.
    package func isDisposable(name: String) -> Bool {
        disposableNames.contains { pattern in
            // The patterns are constants of the conventions; one that does not compile simply matches nothing.
            (try? Regex(pattern)).flatMap { name.wholeMatch(of: $0) } != nil
        }
    }
}

/// The worktree conventions of coding agents Drakkar recognises without running them; an agent it runs brings its own,
/// which replaces the one here (``AgentRegistry/worktreeConventions``).
package enum AgentWorktreeConventions {
    /// The agents in the order a path rule is tried, after the ones Drakkar runs.
    package static let recognized: [AgentWorktreeConvention] = [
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
}
