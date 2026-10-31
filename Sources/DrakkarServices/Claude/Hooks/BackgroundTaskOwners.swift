/// Which subagent started each background task, as far as the hooks told.
///
/// Only the subagent's own `PostToolUse` of the call that started a task names it; `background_tasks`
/// lists the task with no owner.
struct BackgroundTaskOwners: Sendable, Equatable {
    private struct Owner: Equatable {
        let agent: String
        let session: String
    }

    /// The subagent and session of each task a subagent started, by task id.
    private var owners: [String: Owner] = [:]

    /// Takes the task a subagent's event says it started.
    mutating func note(_ event: ClaudeHookEvent) {
        guard let agent = event.subagentID, let task = event.startedTaskID else { return }
        owners[task] = Owner(agent: agent, session: event.sessionID)
    }

    /// Takes `running`, the tasks of `session` that still run: the others are over.
    mutating func take(running: Set<String>, session: String) {
        owners = owners.filter { $0.value.session != session || running.contains($0.key) }
    }

    /// Forgets the tasks subagent `agent` started: it is over, and they are its session's own now.
    mutating func forget(agent: String) {
        owners = owners.filter { $0.value.agent != agent }
    }

    /// Forgets the tasks of the subagents of `session`, which ended.
    mutating func forget(session: String) {
        owners = owners.filter { $0.value.session != session }
    }

    /// The subagent that started task `id`, `nil` when none did or the hooks did not tell.
    func agent(of id: String) -> String? {
        owners[id]?.agent
    }
}
