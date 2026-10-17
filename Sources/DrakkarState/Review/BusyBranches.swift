import DrakkarCore

/// Branches checked out in the project's workspaces and in agents' copies, which base lists leave out.
struct BusyBranches: Sendable, Hashable {
    var workspaces: Set<String> = []
    var agentCopies: Set<String> = []
}

extension ProjectStore {
    /// The branches its workspaces and agents' copies have checked out now.
    var busyBranches: BusyBranches {
        BusyBranches(
            workspaces: Set(workspaces.compactMap(\.branch)),
            agentCopies: Set(agentWorktrees.values.flatMap(\.self).compactMap(\.branch))
        )
    }
}
