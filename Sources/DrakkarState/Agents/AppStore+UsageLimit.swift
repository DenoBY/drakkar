import DrakkarCore
import Foundation

extension AppStore {
    /// When the usage limit the agent in `pane` runs into now starts over, by its last status-line update with
    /// limits, else any agent's: the limits are the account's; `nil` when that does not tell.
    func limitReset(of pane: PaneModel) -> Date? {
        let usage = pane.usage.flatMap { $0.hasLimits ? $0 : nil } ?? lastLimits
        return usage?.limitReset(now: now())
    }

    /// Makes the agent in `pane`, at the usage limit just now, idle once the limit starts over, with no notice
    /// and no ring: the user continues it.
    ///
    /// Nothing tells when the limit is over but its time; a limit without one lasts until the agent's next
    /// event. The check waits until that time, at most ``taskDeadlineCheckInterval``, and stops once the agent
    /// is at the limit no more or its tab closes.
    func scheduleLimitReset(of pane: PaneModel) {
        guard case .limit(let resetsAt?) = pane.status else { return }
        let agentID = pane.agentID
        Task { [weak self] in
            while let wait = self?.endLimit(ofAgent: agentID, at: resetsAt) {
                try? await Task.sleep(for: wait)
            }
        }
    }

    /// Ends the usage limit of agent `agentID` that starts over at `resetsAt` once that time is past.
    ///
    /// - Returns: How long to wait before the next check; `nil` when there is nothing more to check.
    private func endLimit(ofAgent agentID: String, at resetsAt: Date) -> Duration? {
        // Re-check after the wait: the agent may work again, or be at another limit.
        guard let agent = runningAgent(agentID), agent.pane.status == .limit(resetsAt: resetsAt) else { return nil }
        let left = resetsAt.timeIntervalSince(now())
        if left > 0 { return min(.seconds(left), taskDeadlineCheckInterval) }
        let before = agent.pane.displayStatus
        agent.pane.endLimit()
        statusChanged(of: agent, from: before)
        return nil
    }
}

extension PaneModel {
    /// Makes the agent, at the usage limit that just started over, idle.
    func endLimit() {
        status = .idle
        lastActivity = Date()
    }
}
