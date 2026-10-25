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

    /// The hook puts each copy on a branch of its own, `drakkar/<name>`.
    package static let branchPrefix = "drakkar/"

    /// Returns whether `branch` is one the hook made for a subagent's or a workflow agent's copy:
    /// `drakkar/agent-<id>`, `drakkar/wf_<run>-<n>`.
    package static func isCopyBranch(_ branch: String) -> Bool {
        guard branch.hasPrefix(branchPrefix) else { return false }
        let name = String(branch.dropFirst(branchPrefix.count))
        return agentID(name: name) != nil || isWorkflowName(name)
    }

    /// The name a copy's sidebar row shows: its branch once the agent moved it onto one of its own,
    /// otherwise its folder.
    ///
    /// - Parameters:
    ///   - branch: The branch the copy is on; `nil` on a detached HEAD.
    ///   - madeOn: The branch its marker says it was made on; `nil` without a marker.
    ///   - folder: The copy's folder name, such as `agent-a19`.
    /// - Returns: `fix/io` for a branch other than the one it was made on, or for that one once its agent
    ///   renamed it (the marker then names the new name); `folder` for a branch the hook or Claude Code
    ///   made, which says no more than the folder: `drakkar/<folder>`, `worktree-<folder>`,
    ///   `drakkar/agent-…`, `drakkar/wf_…`; `folder` on a detached HEAD too.
    package static func rowName(branch: String?, madeOn: String?, folder: String) -> String {
        guard let branch, !branch.isEmpty else { return folder }
        if let madeOn, branch != madeOn { return branch }
        let made = [branchPrefix + folder, claudeBranchPrefix + folder]
        return made.contains(branch) || isCopyBranch(branch) ? folder : branch
    }

    /// Claude Code's own branch for a worktree it makes without the hook: `worktree-<name>`.
    package static let claudeBranchPrefix = "worktree-"

    /// Returns whether a copy name is one Claude Code gives a workflow's agent.
    package static func isWorkflowName(_ name: String?) -> Bool {
        guard let name else { return false }
        return name.hasPrefix(workflowPrefix) && name.count > workflowPrefix.count
    }

    /// Returns whether `folder` may lie in the copy of the subagent `agentID`: it or one of its parents
    /// has the name Claude Code gives that copy, or any workflow agent's copy, whose name says nothing
    /// of its id.
    ///
    /// A subagent may have changed to a folder inside its copy. A true answer is only a guess; a false
    /// one is certain.
    package static func mayBeCopy(_ folder: URL?, of agentID: String) -> Bool {
        guard let folder else { return false }
        let own = name(agentID: agentID)
        return folder.pathComponents.contains { $0 == own || isWorkflowName($0) }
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
