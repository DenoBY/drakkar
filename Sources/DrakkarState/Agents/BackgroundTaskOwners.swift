import DrakkarCore

/// Which subagent started each background task, as far as the hooks told.
///
/// `background_tasks` lists a subagent's shells and monitors as its session's, with no owner. A subagent
/// that ends its turn while one of its own runs drops out of the list (Claude Code marks it `completed`)
/// and starts again with the same `agent_id` once that task is done, so it works while the task is listed.
/// Only the subagent's own `PostToolUse` of the call that started the task names it.
struct BackgroundTaskOwners: Equatable {
    private struct Owner: Equatable {
        let agent: String
        let session: String
    }

    /// The subagent and session of each task a subagent started, by task id.
    private var owners: [String: Owner] = [:]

    /// Takes the task a subagent's event says it started.
    mutating func note(_ event: HookEvent) {
        guard let agent = event.subagentID, let task = event.startedTaskID else { return }
        owners[task] = Owner(agent: agent, session: event.sessionID)
    }

    /// Takes the list of `event`, which tells which tasks of its session still run: the others are over.
    mutating func take(_ event: HookEvent) {
        guard let running = event.backgroundTasks else { return }
        owners = owners.filter { $0.value.session != event.sessionID || running[$0.key] != nil }
    }

    /// Forgets the tasks subagent `agent` started: it is over, and they are its session's own now.
    mutating func forget(agent: String) {
        owners = owners.filter { $0.value.agent != agent }
    }

    /// Forgets the tasks of the subagents for which `isOver` holds, given the subagent and its session.
    mutating func forget(where isOver: (_ agent: String, _ session: String) -> Bool) {
        owners = owners.filter { !isOver($0.value.agent, $0.value.session) }
    }

    /// Returns whether a subagent started task `id`.
    func isSubagents(_ id: String) -> Bool {
        owners[id] != nil
    }

    /// The subagents that started any of the tasks `ids`.
    func agents(of ids: some Sequence<String>) -> Set<String> {
        Set(ids.compactMap { owners[$0]?.agent })
    }
}
