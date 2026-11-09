import DrakkarModel
import Foundation

extension PaneModel {
    /// Takes `ids`, background shells of the agent found to serve (``AgentTurn/noteServers(_:now:)``).
    func noteServers(_ ids: Set<String>) {
        changeTurn { $0.noteServers(ids, now: Date()) }
    }

    /// Takes the background tasks whose deadline is not after `now` as over (``AgentTurn/expireTasks(at:)``).
    ///
    /// - Returns: The ids of the tasks it took as over.
    func expireTasks(at now: Date) -> Set<String> {
        changeTurn { $0.expireTasks(at: now) }
    }

    /// The agent's last background subagent stopped and the agent did not take up its result: the
    /// turn is over.
    func finishWaiting() {
        changeTurn { $0.finishWaiting(now: Date()) }
    }

    /// Makes the agent, at the usage limit that just started over, idle.
    func endLimit() {
        changeTurn { $0.endLimit(now: Date()) }
    }

    /// Runs `change` on the agent's turn; a status it set as news is the pane's last activity, and work ends the
    /// quiet after a restore.
    @discardableResult
    func changeTurn<Result>(_ change: (inout AgentTurn) -> Result) -> Result {
        let sets = turn.statusSets
        let result = change(&turn)
        guard turn.statusSets != sets else { return result }
        lastActivity = turn.statusSetAt
        if turn.status == .working { isQuietAfterRestore = false }
        return result
    }
}
