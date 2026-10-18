import Foundation

/// Rules for the copies Drakkar's `WorktreeCreate` hook makes for Claude Code's subagents.
package enum SubagentCopy {
    /// Claude Code names a subagent's worktree `agent-<agent_id>`.
    package static let namePrefix = "agent-"

    /// The worktree name Claude Code gives the copy of the subagent `agentID`.
    package static func name(agentID: String) -> String {
        namePrefix + agentID
    }

    /// The subagent a copy name belongs to; `nil` for a name `claude -w` or EnterWorktree chose.
    package static func agentID(name: String?) -> String? {
        guard let name, name.hasPrefix(namePrefix), name.count > namePrefix.count else { return nil }
        return String(name.dropFirst(namePrefix.count))
    }

    /// Claude Code names the copy of a workflow's agent `wf_<run id>-<n>`, which says nothing of the
    /// agent's id: only the agent's `SubagentStart`, whose `cwd` is the copy, ties them.
    package static let workflowPrefix = "wf_"

    /// Returns whether a copy name is one Claude Code gives a workflow's agent.
    package static func isWorkflowName(_ name: String?) -> Bool {
        guard let name else { return false }
        return name.hasPrefix(workflowPrefix) && name.count > workflowPrefix.count
    }

    /// Returns whether `folder` has the name Claude Code gives the copy of the subagent `agentID`, or of
    /// a workflow's agent, whose name says nothing of its id.
    package static func isCopy(_ folder: URL?, of agentID: String) -> Bool {
        guard let name = folder?.lastPathComponent else { return false }
        return name == self.name(agentID: agentID) || isWorkflowName(name)
    }

    /// Returns whether removing a copy loses nothing: no uncommitted changes, and no commits beyond
    /// the one it was made from that its parent's branch does not hold.
    ///
    /// - Parameters:
    ///   - uncommitted: Files with changes, untracked ones included.
    ///   - head: The commit the copy is on.
    ///   - base: The commit it was made from, as its marker has it.
    ///   - commitsBeyondParent: Commits of `head` missing from the parent's branch; `nil` when not read
    ///     because `head` is still `base`.
    /// - Returns: True when nothing in the copy is missing elsewhere.
    package static func isRemovable(uncommitted: Int, head: String, base: String, commitsBeyondParent: Int?) -> Bool {
        guard uncommitted == 0 else { return false }
        return head == base || commitsBeyondParent == 0
    }
}
