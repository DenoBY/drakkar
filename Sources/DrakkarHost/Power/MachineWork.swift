import DrakkarModel

/// The work of a host's own machine that keeps a Mac awake: agents at work, their background work too, and automation
/// runs under way.
///
/// An agent that waits for the user does not count: nothing runs until the user answers.
struct MachineWork: Sendable, Hashable {
    /// Agents in a turn, by key: their pane, or their session outside one.
    private var working: Set<String> = []
    /// Agents whose turn ended while their background subagents or tasks still run.
    private var background: Set<String> = []
    private var runs: Set<String> = []

    /// How many agents work, in a turn or in the background.
    var agents: Int { working.union(background).count }
    /// How many automation runs are under way.
    var runCount: Int { runs.count }
    /// True while anything works.
    var isBusy: Bool { !working.isEmpty || !background.isEmpty || !runs.isEmpty }

    /// Follows what an agent's event says of its work.
    mutating func read(_ event: AgentEvent) {
        let key = event.paneID ?? event.sessionID
        if event.subagentID != nil {
            // A subagent's event lists what still runs in the session: the agent works on while anything does.
            guard !working.contains(key), let work = event.work else { return }
            Self.set(key, in: &background, Self.stillRuns(work))
            return
        }
        if event.endsSession {
            forget(agent: key)
            return
        }
        switch event.status {
        case .working:
            working.insert(key)
            background.remove(key)
        case .needsYou:
            working.remove(key)
            background.remove(key)
        case .some:
            working.remove(key)
            Self.set(key, in: &background, event.work.map(Self.stillRuns) ?? false)
        case nil:
            break
        }
    }

    /// Follows the status of an agent's turn that changed without an event of it: working holds, background work
    /// holds unless the agent waits only for the workspaces it created (their agents count), anything else does not.
    mutating func follow(_ status: AgentStatus, of key: String) {
        switch status {
        case .working:
            working.insert(key)
            background.remove(key)
        case .waiting where !status.waitsOnlyForWorkspaces:
            working.remove(key)
            background.insert(key)
        default:
            forget(agent: key)
        }
    }

    /// Forgets an agent that is gone, such as one whose pane closed.
    mutating func forget(agent key: String) {
        working.remove(key)
        background.remove(key)
    }

    /// Counts an automation run from its start to its end.
    mutating func run(_ id: String, running: Bool) {
        Self.set(id, in: &runs, running)
    }

    /// True when `work` still runs: a subagent, a task, or a task that just ended and wakes the agent.
    private static func stillRuns(_ work: BackgroundWork) -> Bool {
        !work.agentsInFlight.isEmpty || !work.tasks.isEmpty || work.wakeExpected
    }

    private static func set(_ key: String, in keys: inout Set<String>, _ member: Bool) {
        if member { keys.insert(key) } else { keys.remove(key) }
    }
}
