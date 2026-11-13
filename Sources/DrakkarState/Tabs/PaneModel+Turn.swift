import DrakkarModel
import Foundation

extension PaneModel {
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
