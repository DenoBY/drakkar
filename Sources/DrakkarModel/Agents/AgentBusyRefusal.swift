extension AgentStatus {
    /// True while the agent's turn is over and only workspaces it created still work.
    package var waitsOnlyForWorkspaces: Bool {
        if case .waiting(agents: 0, let tasks, let workspaces) = self { return tasks.isEmpty && workspaces > 0 }
        return false
    }

    /// The background tasks of an agent whose turn is over, when they are all it waits for: no subagent,
    /// no workspace; `nil` otherwise.
    package var onlyBackgroundTasks: BackgroundTaskCounts? {
        guard case .waiting(agents: 0, let tasks, workspaces: 0) = self, !tasks.isEmpty else { return nil }
        return tasks
    }
}

extension WorkspaceHold {
    /// What keeps a workspace from `merge_workspace` or `delete_workspace` while its agents are busy with `statuses`.
    package static func busy(_ statuses: [AgentStatus]) -> WorkspaceHold {
        let tasks = statuses.compactMap(\.onlyBackgroundTasks)
        if !tasks.isEmpty, tasks.count == statuses.count {
            return .agentRunsBackground(tasks.reduce(BackgroundTaskCounts(), +))
        }
        guard statuses.allSatisfy(\.waitsOnlyForWorkspaces) else { return .agentWorking }
        // Each child holds one agent only, so the agents' counts add up to the workspaces they wait for.
        let workspaces = statuses.reduce(0) { sum, status in
            guard case .waiting(_, _, let count) = status else { return sum }
            return sum + count
        }
        return .agentWaitsForWorkspaces(workspaces)
    }

    /// `a background shell`, `2 background shells`, or `3 background tasks` for tasks of several kinds.
    static func backgroundPhrase(_ tasks: BackgroundTaskCounts) -> String {
        let kinds = tasks.kinds
        let noun = kinds.count == 1 ? kinds[0].noun : BackgroundTaskKind.other.noun
        return tasks.total == 1 ? "a background \(noun)" : "\(tasks.total) background \(noun)s"
    }
}
