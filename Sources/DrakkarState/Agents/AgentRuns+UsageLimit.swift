import DrakkarModel
import Foundation

extension AgentRuns {
    /// When the usage limit the agent in `pane` ran into at `moment` starts over, by its last status-line update with
    /// limits, else any's of its kind: the limits are the account's; `nil` when that does not tell.
    ///
    /// - Parameters:
    ///   - agent: The agent.
    ///   - pane: Its pane.
    ///   - moment: When its hook came: read later, under load, a limit that started over meanwhile would have no time
    ///     left to end on, as the host reads it.
    /// - Returns: When the limit starts over.
    func limitReset(of agent: AgentKind, in pane: PaneModel, at moment: Date) -> Date? {
        limits.limitReset(of: agent, reporting: pane.usage, at: moment)
    }
}
