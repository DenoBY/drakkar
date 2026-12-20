import Foundation

extension AgentRuns {
    /// When the usage limit the agent in `pane` ran into at `moment` starts over, by its last status-line update with
    /// limits, else any agent's: the limits are the account's; `nil` when that does not tell.
    ///
    /// - Parameters:
    ///   - pane: The agent's pane.
    ///   - moment: When its hook came: read later, under load, a limit that started over meanwhile would have no time
    ///     left to end on, as the host reads it.
    /// - Returns: When the limit starts over.
    func limitReset(of pane: PaneModel, at moment: Date) -> Date? {
        let usage = pane.usage.flatMap { $0.hasLimits ? $0 : nil } ?? lastLimits
        return usage?.limitReset(now: moment)
    }
}
