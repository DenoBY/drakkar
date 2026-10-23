import DrakkarCore
import DrakkarServices
import Observation

/// Holds the sleep guard while agents work and lets it go a while after the last one stops.
///
/// The pause covers the short gaps between an agent's tool calls, so the guard does not flap.
final class SleepKeeper {
    /// How long no agent has to be working before the Mac may sleep again.
    var releaseDelay = Duration.seconds(30)
    /// True while the guard is held.
    private(set) var isHolding = false

    private let sleepGuard: (any SleepGuard)?
    private var releaseTask: Task<Void, Never>?

    init(sleepGuard: (any SleepGuard)?) {
        self.sleepGuard = sleepGuard
    }

    /// Holds the guard while `working`; when work stops, releases it after ``releaseDelay``.
    ///
    /// - Parameters:
    ///   - working: True while an agent is working.
    ///   - enabled: The setting; off releases the guard at once.
    func update(working: Bool, enabled: Bool) {
        guard enabled else {
            stop()
            return
        }
        if working {
            releaseTask?.cancel()
            releaseTask = nil
            guard !isHolding else { return }
            sleepGuard?.hold()
            isHolding = true
        } else if isHolding, releaseTask == nil {
            let delay = releaseDelay
            releaseTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        }
    }

    /// Releases the guard at once, such as when the app quits.
    func stop() {
        releaseTask?.cancel()
        releaseTask = nil
        guard isHolding else { return }
        sleepGuard?.release()
        isHolding = false
    }
}

extension AppStore {
    /// True while an agent in any open project is working, or its background subagents or other tasks
    /// are; hidden tabs count too.
    ///
    /// An agent that waits only for the workspaces it created does not: their agents count.
    var isAnyAgentWorking: Bool {
        projects.contains { project in
            project.tabs.contains { tab in
                tab.orderedPanes.contains { pane in
                    let status = pane.displayStatus
                    return pane.kind == .claude && (status == .working || status.isWaiting)
                        && !status.waitsOnlyForWorkspaces
                }
            }
        }
    }

    /// Feeds the sleep keeper, again whenever a pane's status or the setting changes.
    func watchAgentsForSleep() {
        let (working, enabled) = withObservationTracking {
            (isAnyAgentWorking, settings.keepAwakeWhileWorking)
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchAgentsForSleep() }
        }
        sleepKeeper.update(working: working, enabled: enabled)
    }
}
