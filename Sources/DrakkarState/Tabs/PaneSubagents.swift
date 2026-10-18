import DrakkarCore
import Foundation

/// What a pane's hooks told about the subagents of its agent: which run, and which asks the user.
///
/// A subagent's own events do not change the pane's status, except a question or a permission prompt:
/// the agent's turn ends with its own `Stop`, and while background subagents still run the pane waits
/// for them (`waiting · 2 agents`) instead of being done (`Main.dc.html`, "waiting · N agents").
struct PaneSubagents: Equatable {
    /// Subagents that started (`SubagentStart`) or asked and have not stopped, by `agent_id`.
    private(set) var running: Set<String> = []
    /// The subagent whose question or permission prompt is up.
    private(set) var asking: String?
    /// The pane's status under that question: what it goes back to once the question is answered.
    var statusUnderAsk: AgentStatus?

    mutating func start(_ id: String) {
        running.insert(id)
    }

    mutating func stop(_ id: String) {
        running.remove(id)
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
        switch event.name {
        case .userPromptSubmit where !event.isInjectedPrompt, .sessionEnd:
            // The user's next prompt or the end of the session: a lost `SubagentStop` must not keep the
            // pane waiting. A prompt Claude Code injects, such as a background subagent's result,
            // continues the work.
            subagents = PaneSubagents()
        case .postToolUse where event.toolStatus == "completed":
            // The `Agent` call returned its subagent's answer, even when its `SubagentStop` got lost.
            if let id = event.toolAgentID { subagents.stop(id) }
        default:
            break
        }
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

    /// Takes an event of subagent `id`: its start and stop count, a question makes the pane need the
    /// user, the asker's next event takes that back.
    private func applySubagentStatus(of event: HookEvent, id: String) {
        switch event.name {
        case .subagentStart: subagents.start(id)
        case .subagentStop: subagents.stop(id)
        default: break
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
