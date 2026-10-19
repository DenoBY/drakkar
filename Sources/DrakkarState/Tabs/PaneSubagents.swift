import DrakkarCore
import Foundation

/// What a pane's hooks told about the subagents of its agent: which run, and which asks the user.
///
/// A subagent's own events do not change the pane's status, except a question or a permission prompt:
/// the agent's turn ends with its own `Stop`, and while background subagents still run the pane waits
/// for them (`waiting · 2 agents`) instead of being done (`Main.dc.html`, "waiting · N agents").
///
/// The `background_tasks` list of `Stop` and `SubagentStop` is the truth about which run; `SubagentStart`
/// and `SubagentStop` keep the set where an event has no list, and a lost `SubagentStop` (a subagent
/// stopped from `/tasks`, one that failed) is corrected by the next list.
struct PaneSubagents: Equatable {
    /// Subagents that started (`SubagentStart`) or asked and have not stopped, by `agent_id`.
    private(set) var running: Set<String> = []
    /// The subagent whose question or permission prompt is up.
    private(set) var asking: String?
    /// The pane's status under that question: what it goes back to once the question is answered.
    var statusUnderAsk: AgentStatus?
    /// True from the agent's `Stop` until its next prompt: no turn of it runs.
    private(set) var isTurnOver = false
    /// True once a subagent ended while no turn of the agent ran: Claude Code wakes the agent with its
    /// result, a prompt that comes without `source` (Claude Code 2.1.303 sends none).
    private(set) var isWakePending = false

    mutating func start(_ id: String) {
        running.insert(id)
    }

    mutating func stop(_ id: String) {
        running.remove(id)
        if isTurnOver { isWakePending = true }
    }

    /// Takes `list`, the session's background subagents in flight, as the ones that run; `stopping`,
    /// the subagent whose `SubagentStop` sent it, is over.
    mutating func take(_ list: Set<String>, stopping: String? = nil) {
        running = list
        if let stopping { running.remove(stopping) }
    }

    /// Notes that subagent `id` asks the user, over the pane's `status`.
    mutating func ask(_ id: String, over status: AgentStatus) {
        // It asks, so it runs, even if its `SubagentStart` got lost.
        running.insert(id)
        if asking == nil { statusUnderAsk = status }
        asking = id
    }

    /// Ends the question that is up.
    ///
    /// - Returns: The status under it.
    mutating func endAsk() -> AgentStatus? {
        defer {
            asking = nil
            statusUnderAsk = nil
        }
        return statusUnderAsk
    }

    /// The agent's turn ended: until its next prompt, a subagent that ends wakes it.
    mutating func endTurn() {
        isTurnOver = true
        isWakePending = false
    }

    /// The agent's turn started; `wakeUp` when Claude Code woke it with its subagents' results.
    mutating func startTurn(wakeUp: Bool) {
        isTurnOver = false
        isWakePending = false
        // The user's prompt or the end of the session: a lost `SubagentStop` must not keep the pane
        // waiting; the next `Stop`'s list tells which still run.
        if !wakeUp { self = PaneSubagents() }
    }

    /// True when `event` is the prompt Claude Code wakes the agent with, a background subagent's result,
    /// rather than the user's: it says so in `source`, or comes without `source` after such an end.
    func isWakeUp(_ event: HookEvent) -> Bool {
        guard event.name == .userPromptSubmit, event.subagentID == nil else { return false }
        if event.isInjectedPrompt { return true }
        return event.source == nil && isWakePending
    }

    /// The status of a pane whose agent reports `status`: the end of a turn while background subagents
    /// run waits for them.
    func resting(_ status: AgentStatus) -> AgentStatus {
        switch status {
        case .done where !running.isEmpty, .waitingForAgents: .waitingForAgents(running.count)
        default: status
        }
    }
}

extension PaneModel {
    /// Takes the status one of the agent's hook events or one of its subagents' says.
    func applyStatus(of event: HookEvent) {
        if let id = event.subagentID {
            applySubagentStatus(of: event, id: id)
            return
        }
        let wasAsked = subagents.asking != nil
        noteSubagents(inOwn: event)
        guard let reported = event.agentStatus else {
            if event.name == .sessionEnd, wasAsked || status.isWaitingForAgents { setStatus(.idle, at: event) }
            return
        }
        let own = subagents.resting(reported)
        // A subagent's question stays up over the agent's own work; it goes on under it.
        if subagents.asking != nil, own != .needsYou {
            subagents.statusUnderAsk = own
            return
        }
        setStatus(own, at: event)
    }

    /// Takes what an event of the agent itself tells about its subagents and its turn.
    private func noteSubagents(inOwn event: HookEvent) {
        switch event.name {
        case .userPromptSubmit:
            subagents.startTurn(wakeUp: subagents.isWakeUp(event))
        case .sessionEnd:
            subagents = PaneSubagents()
        case .postToolUse where event.toolStatus == "completed", .postToolUseFailure where event.toolName == "Agent":
            // The `Agent` call returned its subagent's answer, or failed, even when its `SubagentStop`
            // got lost.
            if let id = event.toolAgentID { subagents.stop(id) }
        case .stop, .stopFailure:
            if let list = event.backgroundAgents { subagents.take(list) }
            subagents.endTurn()
            // A turn ends only once a foreground subagent's question is over: one still up is a
            // background subagent's.
            if let asker = subagents.asking, !subagents.running.contains(asker) { _ = subagents.endAsk() }
        default:
            break
        }
    }

    /// Takes an event of subagent `id`: its start and stop count, a question makes the pane need the
    /// user, the asker's next event takes that back.
    private func applySubagentStatus(of event: HookEvent, id: String) {
        switch event.name {
        case .subagentStart:
            subagents.start(id)
        case .subagentStop:
            subagents.stop(id)
            if let list = event.backgroundAgents { subagents.take(list, stopping: id) }
        case .stopFailure:
            // An API error ended it; no `SubagentStop` follows.
            subagents.stop(id)
        default:
            break
        }
        if event.agentStatus == .needsYou {
            subagents.ask(id, over: status)
            statusDetail = event.toolName
            setStatus(.needsYou, at: event)
            return
        }
        if subagents.asking == id {
            // Answered, or the asker went on or stopped another way.
            setStatus(subagents.resting(subagents.endAsk() ?? .working), at: event)
        } else if let under = subagents.statusUnderAsk {
            subagents.statusUnderAsk = subagents.resting(under)
        } else if status.isWaitingForAgents, subagents.resting(status) != status {
            setStatus(subagents.resting(status), at: event)
        }
    }

    /// The agent's last background subagent stopped and the agent did not take up its result: the
    /// turn is over.
    func finishWaiting() {
        guard status == .waitingForAgents(0) else { return }
        status = .done
        lastActivity = Date()
    }

    private func setStatus(_ new: AgentStatus, at event: HookEvent) {
        status = new
        hookStatusDate = event.receivedAt ?? Date()
        lastActivity = hookStatusDate
        if new == .working { isQuietAfterRestore = false }
    }
}

nonisolated extension AgentStatus {
    /// True while the agent's turn is over and its background subagents still run.
    package var isWaitingForAgents: Bool {
        if case .waitingForAgents = self { return true }
        return false
    }
}
