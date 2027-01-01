#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Rules for the copies Drakkar's `WorktreeCreate` hook makes for an agent's subagents.
package enum SubagentCopy {
    /// The hook puts each copy on a branch of its own, `drakkar/<name>`.
    package static let branchPrefix = "drakkar/"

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

/// How an agent names the copies its `WorktreeCreate` hook asks for: one per subagent, named after the
/// subagent's id, and one per workflow agent, whose name says nothing of the agent.
package struct SubagentCopyNames: Sendable, Hashable {
    /// What a subagent's copy is named before the subagent's id, such as `agent-`.
    package var agentPrefix: String
    /// What a workflow agent's copy starts with, such as `wf_`; `nil` for an agent without workflows.
    ///
    /// Only the agent's start, in the copy's folder, ties such a copy to its agent.
    package var workflowPrefix: String?

    package init(agentPrefix: String, workflowPrefix: String? = nil) {
        self.agentPrefix = agentPrefix
        self.workflowPrefix = workflowPrefix
    }

    /// The name of the copy of the subagent `agentID`.
    package func name(agentID: String) -> String {
        agentPrefix + agentID
    }

    /// The subagent a copy name belongs to; `nil` for a name of another kind, such as one the user chose.
    package func agentID(name: String?) -> String? {
        guard let name, name.hasPrefix(agentPrefix), name.count > agentPrefix.count else { return nil }
        return String(name.dropFirst(agentPrefix.count))
    }

    /// Returns whether a copy name is one the agent gives a workflow's agent.
    package func isWorkflowName(_ name: String?) -> Bool {
        guard let name, let workflowPrefix else { return false }
        return name.hasPrefix(workflowPrefix) && name.count > workflowPrefix.count
    }

    /// Returns whether `folder` may lie in the copy of the subagent `agentID`: it or one of its parents
    /// has the name of that copy, or of any workflow agent's copy, whose name says nothing of its id.
    ///
    /// A subagent may have changed to a folder inside its copy. A true answer is only a guess; a false
    /// one is certain.
    package func mayBeCopy(_ folder: URL?, of agentID: String) -> Bool {
        guard let folder else { return false }
        let own = name(agentID: agentID)
        return folder.pathComponents.contains { $0 == own || isWorkflowName($0) }
    }
}

extension Sequence<SubagentCopyNames> {
    /// The subagent a copy name belongs to under any of these namings.
    package func agentID(name: String?) -> String? {
        lazy.compactMap { $0.agentID(name: name) }.first
    }

    /// Returns whether a copy name is a workflow agent's under any of these namings.
    package func isWorkflowName(_ name: String?) -> Bool {
        contains { $0.isWorkflowName(name) }
    }

    package func shortName(_ name: String, folder: String) -> String {
        name == folder ? agentID(name: name) ?? name : name
    }
}

extension AgentRegistry {
    /// How the agents Drakkar runs name their subagents' copies; a copy's marker names no agent, so each
    /// is tried in turn.
    package var subagentCopyNames: [SubagentCopyNames] {
        all.compactMap(\.worktrees.subagentCopies)
    }

    /// Returns whether `branch` is one the hook made for a subagent's or a workflow agent's copy, such as
    /// `drakkar/agent-<id>` or `drakkar/wf_<run>-<n>`.
    package func isCopyBranch(_ branch: String) -> Bool {
        guard branch.hasPrefix(SubagentCopy.branchPrefix) else { return false }
        let name = String(branch.dropFirst(SubagentCopy.branchPrefix.count))
        let names = subagentCopyNames
        return names.agentID(name: name) != nil || names.isWorkflowName(name)
    }

    /// The name a copy's sidebar row shows: its branch once the agent moved it onto one of its own,
    /// otherwise its folder.
    ///
    /// - Parameters:
    ///   - branch: The branch the copy is on; `nil` on a detached HEAD.
    ///   - madeOn: The branch its marker says it was made on; `nil` without a marker.
    ///   - folder: The copy's folder name, such as `agent-a19`.
    /// - Returns: `fix/io` for a branch other than the one it was made on, or for that one once its agent
    ///   renamed it (the marker then names the new name); `folder` for a branch the hook or an agent made,
    ///   which says no more than the folder: `drakkar/<folder>`, an agent's own prefix and `folder` (such
    ///   as `worktree-<folder>`), a subagent's or workflow agent's copy branch; `folder` on a detached
    ///   HEAD too.
    package func copyRowName(branch: String?, madeOn: String?, folder: String) -> String {
        guard let branch, !branch.isEmpty else { return folder }
        if let madeOn, branch != madeOn { return branch }
        let made =
            [SubagentCopy.branchPrefix + folder] + all.flatMap { $0.worktrees.branchPrefixes.map { $0 + folder } }
        return made.contains(branch) || isCopyBranch(branch) ? folder : branch
    }
}
