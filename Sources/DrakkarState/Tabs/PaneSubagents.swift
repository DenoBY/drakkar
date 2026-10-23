import DrakkarCore
import Foundation

/// What a pane's hooks told about the subagents of its agent: which run, and which asks the user.
///
/// A subagent's own events do not change the pane's status, except a question or a permission prompt:
/// the agent's turn ends with its own `Stop`, and while background subagents still run the pane waits
/// for them (`waiting · 2 agents`) instead of being done.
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
    /// What the agent itself asked under that question, while it was asking too.
    var askUnder: AgentAsk?

    mutating func start(_ id: String) {
        running.insert(id)
    }

    mutating func stop(_ id: String) {
        running.remove(id)
    }

    /// Takes `list`, the session's background subagents in flight, as the ones that run; `stopping`,
    /// the subagent whose `SubagentStop` sent it, is over.
    mutating func take(_ list: Set<String>, stopping: String? = nil) {
        running = list
        if let stopping { running.remove(stopping) }
    }

    /// Notes that subagent `id` asks the user, over the pane's `status` and what the pane asks.
    mutating func ask(_ id: String, over status: AgentStatus, asking ask: AgentAsk?) {
        // It asks, so it runs, even if its `SubagentStart` got lost.
        running.insert(id)
        if asking == nil {
            statusUnderAsk = status
            askUnder = status == .needsYou ? ask : nil
        }
        asking = id
    }

    /// Ends the question that is up.
    ///
    /// - Returns: The status under it.
    mutating func endAsk() -> AgentStatus? {
        defer {
            asking = nil
            statusUnderAsk = nil
            askUnder = nil
        }
        return statusUnderAsk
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
    /// Takes the status one of the agent's hook events or one of its subagents' says, and `ask`, what
    /// the event asks of the user.
    func applyStatus(of event: HookEvent, ask: AgentAsk?) {
        if let id = event.subagentID {
            applySubagentStatus(of: event, id: id, ask: ask)
            return
        }
        let wasAsked = subagents.asking != nil
        noteSubagents(inOwn: event)
        guard let reported = event.agentStatus else {
            if event.name == .sessionEnd, wasAsked || status.isWaitingForAgents { setStatus(.idle, at: event) }
            return
        }
        let own = subagents.resting(reported)
        // A subagent's question stays up over the agent's own work; it goes on under it. The agent's own
        // question shows and stays once the subagent's is answered.
        if subagents.asking != nil {
            subagents.statusUnderAsk = own
            subagents.askUnder = own == .needsYou ? ask : nil
            guard own == .needsYou else { return }
        }
        setStatus(own, at: event)
        self.ask = own == .needsYou ? ask : nil
    }

    /// Takes what an event of the agent itself tells about its subagents and its turn.
    private func noteSubagents(inOwn event: HookEvent) {
        switch event.name {
        case .userPromptSubmit where !event.isInjectedPrompt, .sessionEnd:
            // The user's prompt or the end of the session: a lost `SubagentStop` must not keep the pane
            // waiting; the next `Stop`'s list tells which still run. Claude Code's prompt that wakes the
            // agent with a background task's result continues the work.
            subagents = PaneSubagents()
        case .postToolUse where event.toolStatus == "completed":
            // The `Agent` call returned its subagent's answer, even when its `SubagentStop` got lost.
            if let id = event.toolAgentID { subagents.stop(id) }
        case .stop, .stopFailure:
            if let list = event.backgroundAgents { subagents.take(list) }
            // A turn ends only once a foreground subagent's question is over: one still up is a
            // background subagent's.
            if let asker = subagents.asking, !subagents.running.contains(asker) { _ = subagents.endAsk() }
        default:
            break
        }
    }

    /// Takes an event of subagent `id`: its start and stop count, a question makes the pane need the
    /// user, the asker's next event takes that back.
    private func applySubagentStatus(of event: HookEvent, id: String, ask: AgentAsk?) {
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
            subagents.ask(id, over: status, asking: self.ask)
            statusDetail = event.toolName
            setStatus(.needsYou, at: event)
            self.ask = ask
            return
        }
        if subagents.asking == id {
            // Answered, or the asker went on or stopped another way.
            let under = subagents.askUnder
            let back = subagents.resting(subagents.endAsk() ?? .working)
            setStatus(back, at: event)
            self.ask = back == .needsYou ? under : nil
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
