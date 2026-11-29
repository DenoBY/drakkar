import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One run of an automation in a process of its own (`drakkar-host automation-run`): its steps, its output and its
/// end are the process's, so the daemon that started it may give way or stop while it runs, and the result is the
/// run's own whoever reads it.
///
/// The machine's side starts it holding the run's lock (``AutomationRunProcesses``); the scheduler wrote the run's
/// record and start file before.
package struct AutomationRunSupervisor: Sendable {
    private let parts: AutomationRunnerParts
    private let places: AutomationPlaces
    private let runs: AutomationRunStore
    private let steps: AutomationRunSteps
    private let end: AutomationRunEnd

    /// - Parameter parts: What the run works with, as the scheduler's.
    package init(parts: AutomationRunnerParts) {
        self.parts = parts
        let places = parts.places
        self.places = places
        runs = AutomationRunStore(places: places, log: parts.log)
        let inbox = InboxFolder(places: places)
        steps = AutomationRunSteps(parts: parts, catalog: parts.store(), places: places, runs: runs, inbox: inbox)
        end = AutomationRunEnd(parts: parts, places: places, runs: runs, inbox: inbox)
    }

    /// Runs the run to its end and settles it: its record, its Inbox items, and the notices of them for a scheduler.
    ///
    /// The run stops at its limit as in the scheduler's process, and at the first element of `stops`, for its cause.
    /// The limit counts awake time from this process's start, and the time before it whole (``AutomationRunBudget``).
    ///
    /// - Parameters:
    ///   - id: The run.
    ///   - stops: The user's Stop of it, or the system's.
    /// - Returns: False when the run waits for no process: its record ended, or its start file is gone.
    package func run(_ id: UUID, stops: AsyncStream<AutomationRunStopCause>) async -> Bool {
        guard let context = AutomationRunStart.read(places.runStart(of: id)) else {
            parts.log.info("A run's process found no start of its run")
            return false
        }
        guard runs.find(id)?.status == .running else {
            // A scheduler found the run without its process before it started, and settled it.
            parts.log.info("A run's process found its run ended")
            return false
        }
        let state = RunState(context.run)
        let budget = AutomationRunBudget(of: context.run, now: parts.now(), awake: parts.awake)
        let steps = steps
        let end = end
        let work = Task {
            await steps.perform(context, budget: budget) { session in
                end.write(state.started(session))
            }
        }
        let stopping = Task {
            for await cause in stops {
                state.stop(cause)
                work.cancel()
                return
            }
        }
        let limit = Task {
            var left = budget.remaining
            while left > .zero {
                try await Task.sleep(for: left, clock: .suspending)
                left = budget.remaining
            }
            state.stop(.timeout)
            work.cancel()
        }
        let outcome = await work.value
        stopping.cancel()
        limit.cancel()
        let items = await end.settle(context, run: state.run, outcome: outcome, stopCause: state.cause)
        if !items.isEmpty {
            try? FileManager.default.createDirectory(at: places.runNotices, withIntermediateDirectories: true)
            do throws(AutomationStoreError) {
                let notices = AutomationRunNotices(items: items.map(\.id))
                try AutomationRunNotices.write(notices, to: places.runNotices(of: id))
            } catch {
                parts.log.error("A run's notices were not written", detail: error.description)
            }
        }
        end.removeFiles(of: id)
        return true
    }
}

/// The record of a run as it goes in its process, and why it was stopped.
private final class RunState: Sendable {
    private let state: Mutex<(run: AutomationRun, cause: AutomationRunStopCause?)>

    init(_ run: AutomationRun) {
        state = Mutex((run, nil))
    }

    var run: AutomationRun { state.withLock { $0.run } }
    var cause: AutomationRunStopCause? { state.withLock { $0.cause } }

    /// Notes the agent's session.
    ///
    /// - Returns: The record with it.
    func started(_ session: String) -> AutomationRun {
        state.withLock { state in
            state.run.sessionID = session
            return state.run
        }
    }

    /// Notes why the run stops; the first reason stays.
    func stop(_ cause: AutomationRunStopCause) {
        state.withLock { $0.cause = $0.cause ?? cause }
    }
}
