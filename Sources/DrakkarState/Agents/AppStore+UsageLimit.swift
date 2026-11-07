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
    /// is at the limit no more, its tab closes or a newer limit's check takes over.
    func scheduleLimitReset(of pane: PaneModel) {
        guard pane.status.limitResetsAt != nil else { return }
        let agentID = pane.agentID
        let paneID = pane.id
        let watch = UUID()
        limitWatches[paneID] = watch
        Task { [weak self] in
            while let wait = self?.endLimit(ofAgent: agentID, watch: watch) {
                try? await Task.sleep(for: wait)
            }
            if self?.limitWatches[paneID] == watch { self?.limitWatches[paneID] = nil }
        }
    }

    /// Ends the usage limit of agent `agentID` once the time it starts over is past, while `watch` is its pane's
    /// watch.
    ///
    /// - Returns: How long to wait before the next check; `nil` when there is nothing more to check.
    private func endLimit(ofAgent agentID: String, watch: UUID) -> Duration? {
        // Re-check after the wait: the agent may work again, be at another limit, or another check may watch it.
        guard let agent = runningAgent(agentID), limitWatches[agent.pane.id] == watch,
            let resetsAt = agent.pane.status.limitResetsAt
        else { return nil }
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
        limitEnded = true
    }
}
