import DrakkarModel

/// The work of a host's own machine that keeps a Mac awake: agents at work, their background work too, and automation
/// runs under way.
///
/// An agent that waits for the user counts only while a phone is paired with the machine: an answer from it needs the
/// machine awake.
struct MachineWork: Sendable, Hashable {
    /// Agents in a turn, by key: their pane, or their session outside one.
    private var working: Set<String> = []
    /// Agents whose turn ended while their background subagents or tasks still run.
    private var background: Set<String> = []
    /// Agents that wait for the user's answer.
    private var asking: Set<String> = []
    private var runs: Set<String> = []
    /// Whether a phone is paired with the machine.
    var hasDevice = false

    /// How many agents work, in a turn or in the background.
    var agents: Int { working.union(background).count }
    /// How many agents wait for an answer a paired phone may give, those with background work aside; none without one.
    var waiting: Int { hasDevice ? asking.subtracting(working).subtracting(background).count : 0 }
    /// How many automation runs are under way.
    var runCount: Int { runs.count }
    /// True while anything works, or waits for a paired phone.
    var isBusy: Bool { !working.isEmpty || !background.isEmpty || !runs.isEmpty || waiting > 0 }

    /// Follows what an agent's event says of its work.
    mutating func read(_ event: AgentEvent) {
        let key = event.paneID ?? event.sessionID
        if event.subagentID != nil {
            // A subagent's event lists what still runs in the session: the agent works on while anything does.
            guard !working.contains(key), let work = event.work else { return }
            Self.set(key, in: &background, work.holds)
            return
        }
        if event.endsSession {
            forget(agent: key)
            return
        }
        switch event.status {
        case .working:
            work(key)
        case .needsYou:
            ask(key)
        case .some:
            working.remove(key)
            asking.remove(key)
            Self.set(key, in: &background, event.work?.holds ?? false)
        case nil:
            break
        }
    }

    /// Follows the status of an agent's turn that changed without an event of it: working holds, background work
    /// holds unless the agent waits only for the workspaces it created (their agents count), a wait for the user holds
    /// for a paired phone, anything else does not.
    mutating func follow(_ status: AgentStatus, of key: String) {
        switch status {
        case .working:
            work(key)
        case .needsYou:
            ask(key)
        case .waiting where !status.waitsOnlyForWorkspaces:
            working.remove(key)
            asking.remove(key)
            background.insert(key)
        default:
            forget(agent: key)
        }
    }

    /// Follows whether an agent's turn waits for the user, whoever of it asks: a subagent's question and the one at the
    /// agent's start are told by no event of the agent itself.
    ///
    /// - Returns: True when it changed.
    mutating func follow(asks: Bool, of key: String) -> Bool {
        guard asking.contains(key) != asks else { return false }
        Self.set(key, in: &asking, asks)
        return true
    }

    /// Forgets an agent that is gone, such as one whose pane closed.
    mutating func forget(agent key: String) {
        working.remove(key)
        background.remove(key)
        asking.remove(key)
    }

    /// Counts an automation run from its start to its end.
    mutating func run(_ id: String, running: Bool) {
        Self.set(id, in: &runs, running)
    }

    private mutating func work(_ key: String) {
        working.insert(key)
        background.remove(key)
        asking.remove(key)
    }

    private mutating func ask(_ key: String) {
        working.remove(key)
        background.remove(key)
        asking.insert(key)
    }

    private static func set(_ key: String, in keys: inout Set<String>, _ member: Bool) {
        if member { keys.insert(key) } else { keys.remove(key) }
    }
}
