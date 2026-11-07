import DrakkarCore
import Foundation
import os

private let log = Logger(subsystem: "dev.drakkar", category: "hooks")

extension AppStore {
    /// Ends the background tasks of the agent in `pane` as their deadlines pass while its turn is over and it
    /// waits for them, as the next list without them would (``PaneModel/expireTasks(at:)``).
    ///
    /// No event tells that a task with a time limit is over: a monitor of a subagent that is over wakes
    /// nobody. The check repeats until no task with a deadline is left, the agent works again or its tab
    /// closes; it waits until the next deadline, at most ``taskDeadlineCheckInterval``.
    func watchTaskDeadlines(of pane: PaneModel) {
        guard nextTaskDeadline(of: pane) != nil, deadlineWatchedPanes.insert(pane.id).inserted else { return }
        let agentID = pane.agentID
        let paneID = pane.id
        Task { [weak self] in
            while let wait = self?.expireTasks(ofAgent: agentID) {
                try? await Task.sleep(for: wait)
            }
            self?.deadlineWatchedPanes.remove(paneID)
        }
    }

    /// Ends the tasks of agent `agentID` whose deadline passed.
    ///
    /// - Returns: How long to wait before the next check; `nil` when there is nothing more to check.
    private func expireTasks(ofAgent agentID: String) -> Duration? {
        guard let agent = runningAgent(agentID), let next = nextTaskDeadline(of: agent.pane) else { return nil }
        let now = now()
        let left = next.timeIntervalSince(now)
        if left > 0 { return min(.seconds(left), taskDeadlineCheckInterval) }
        let pane = agent.pane
        let before = pane.displayStatus
        let statusBefore = pane.status
        let over = pane.expireTasks(at: now)
        log.info("Background tasks past their deadline are over: \(over.sorted(), privacy: .public)")
        let outcome = endTurn(of: pane)
        statusChanged(of: agent, from: before)
        if pane.status == .waiting(agents: 0), statusBefore != pane.status { awaitWake(of: pane) }
        // At the usage limit or in error, the turn is over though the agent is not done.
        guard pane.status == .done || outcome != .goesOn else { return .zero }
        // The turn is over, as at a Stop with nothing running.
        if let place = agent.place {
            place.project.scheduleMergeChecks(after: [place.project.workspace(of: place.tab)])
            if pane.holdingWorkspaces == 0 {
                endDeferredDelete(of: pane, in: place.project, turnFailed: outcome == .error)
            }
        }
        return nil
    }

    /// The earliest deadline of the background tasks the agent in `pane` waits for; `nil` unless its turn is
    /// over and it waits.
    private func nextTaskDeadline(of pane: PaneModel) -> Date? {
        guard pane.kind.isAgent, pane.exit == nil, pane.status.isWaiting else { return nil }
        return pane.subagents.nextDeadline
    }
}
