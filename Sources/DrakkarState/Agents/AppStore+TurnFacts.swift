import DrakkarModel
import Foundation
import os

private let log = Logger(subsystem: "dev.drakkar", category: "hooks")

extension AppStore {
    /// Takes a fact this Mac's host found about the turn of the agent in the pane `agentID`, or that another client
    /// told it, and does what the change calls for: the host waits for the agents' wake, prompt and registry, watches
    /// the deadlines of their tasks and the ends of their usage limits and checks their shells for servers, the
    /// window only follows.
    ///
    /// The fact comes after the events the host read before it, as the pane took them; one that a later event
    /// outran changes nothing.
    func take(_ fact: AgentTurnFact, ofAgent agentID: String) {
        // The window counts the workspaces that hold its agents, and answers their waits for reports, itself.
        guard !fact.isOfHold, let agent = runningAgent(agentID) else { return }
        let pane = agent.pane
        let before = pane.displayStatus
        let wasWaiting = pane.status.isWaiting
        let changed = pane.changeTurn { $0.take(fact, now: Date()) }
        // The registry's first word of the agent's process changes no turn, and is told for the process.
        if case .registry(let live, _) = fact, !pane.isStarting, pane.exit == nil { pane.processID = live.pid }
        guard changed else { return }
        switch fact {
        case .wakeLapsed:
            let outcome = endTurn(of: pane)
            statusChanged(of: agent, from: before)
            // While workspaces it created hold it, their release ends the turn.
            if let place = agent.place, pane.holdingWorkspaces == 0 {
                endDeferredDelete(of: pane, in: place.project, turnFailed: outcome == .error)
            }
        case .idleSettled:
            // No end of turn came: the idle is what the agent was stopped at, which the Inbox waited to know.
            inbox.noteAgentStatusChanged()
        case .tasksExpired:
            log.info("Background tasks past their deadline are over")
            endTurnAfterWait(of: agent, from: before)
        case .serversFound:
            guard wasWaiting else {
                statusChanged(of: agent, from: before)
                return
            }
            endTurnAfterWait(of: agent, from: before)
        default:
            statusChanged(of: agent, from: before)
        }
    }

    /// Ends the turn of `agent`, which waited for its background work until a check found it over, as a Stop with
    /// nothing running would; at the usage limit or in error the turn is over though the agent is not done.
    private func endTurnAfterWait(of agent: RunningAgent, from before: AgentStatus) {
        let pane = agent.pane
        let outcome = endTurn(of: pane)
        statusChanged(of: agent, from: before)
        guard pane.status == .done || outcome != .goesOn, let place = agent.place else { return }
        place.project.scheduleMergeChecks(after: [place.project.workspace(of: place.tab)])
        if pane.holdingWorkspaces == 0 {
            endDeferredDelete(of: pane, in: place.project, turnFailed: outcome == .error)
        }
    }
}
