import Foundation

extension AppStore {
    /// When the usage limit the agent in `pane` runs into now starts over, by its last status-line update with
    /// limits, else any agent's: the limits are the account's; `nil` when that does not tell.
    func limitReset(of pane: PaneModel) -> Date? {
        let usage = pane.usage.flatMap { $0.hasLimits ? $0 : nil } ?? lastLimits
        return usage?.limitReset(now: now())
    }
}
