import DrakkarModel
import Foundation
import os

private let log = Logger(subsystem: "dev.drakkar", category: "hooks")

extension AppStore {
    /// Takes a fact this Mac's host found about the turn of the agent in the pane `agentID`, or that another client
    /// told it, and does what the change calls for: the host waits for the agents' wake, prompt and registry, watches
    /// the deadlines of their tasks and the ends of their usage limits, checks their shells for servers, counts the
    /// workspaces that hold them and answers their waits for those workspaces' reports; the window only follows.
    ///
    /// The fact comes after the events the host read before it, as the pane took them; one that a later event
    /// outran changes nothing.
    func take(_ fact: AgentTurnFact, ofAgent agentID: String) {
        guard let agent = runningAgent(agentID) else { return }
        if case .children(let children) = fact {
            take(children, of: agent)
        } else {
            take(fact, of: agent)
        }
    }

    /// Takes `fact` about the turn of `agent`, other than the host's count of its workspaces.
    private func take(_ fact: AgentTurnFact, of agent: RunningAgent) {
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
            if let place = agent.place {
                follow(
                    pane.turn.deferredDeleteStep(afterWait: fact, outcome: outcome),
                    ofDeferredDeleteOf: pane,
                    in: place.project
                )
            }
        case .idleSettled:
            // No end of turn came: the idle is what the agent was stopped at, which the Inbox waited to know.
            inbox.noteAgentStatusChanged()
        case .tasksExpired:
            log.info("Background tasks past their deadline are over")
            endTurnAfterWait(of: agent, after: fact, from: before)
        case .serversFound:
            guard wasWaiting else {
                statusChanged(of: agent, from: before)
                return
            }
            endTurnAfterWait(of: agent, after: fact, from: before)
        default:
            statusChanged(of: agent, from: before)
        }
    }

    /// Takes the host's count of the workspaces `agent` created that hold it (``AgentTurn/takeChildren(_:now:)``); one
    /// no workspace holds any more is done, an error when one that held it ended in failure, or at the usage limit one
    /// ran into, with a ring on its tab when the user did not see it but no notice: each workspace told of its own end.
    private func take(_ children: ChildHolds, of agent: RunningAgent) {
        let pane = agent.pane
        let before = pane.displayStatus
        let wakes = pane.wakesForReports
        let change = pane.changeTurn { $0.takeChildren(children, now: now()) }
        guard let place = agent.place else { return }
        let project = place.project
        switch change {
        case .heldAgain:
            dropFalseDone(of: pane, in: place.tab, of: project, wakes: wakes)
        case .released(_?):
            pane.lastActivity = Date()
            noteUnseen(of: pane, in: place.tab, of: project, from: before)
            // An agent's child that stopped waiting may be merged into its parent already.
            project.scheduleMergeChecks(after: [project.workspace(of: place.tab)])
            follow(.after(change), ofDeferredDeleteOf: pane, in: project)
        case .none, .held, .released(nil):
            break
        }
    }

    /// Ends the turn of `agent`, which waited for its background work until a check found it over, as a Stop with
    /// nothing running would; at the usage limit or in error the turn is over though the agent is not done.
    private func endTurnAfterWait(of agent: RunningAgent, after fact: AgentTurnFact, from before: AgentStatus) {
        let pane = agent.pane
        let outcome = endTurn(of: pane)
        statusChanged(of: agent, from: before)
        guard pane.status == .done || outcome != .goesOn, let place = agent.place else { return }
        place.project.scheduleMergeChecks(after: [place.project.workspace(of: place.tab)])
        follow(
            pane.turn.deferredDeleteStep(afterWait: fact, outcome: outcome),
            ofDeferredDeleteOf: pane,
            in: place.project
        )
    }
}
