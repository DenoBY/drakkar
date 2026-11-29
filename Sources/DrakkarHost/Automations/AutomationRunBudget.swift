import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a run has left of ``AutomationRunner/runLimit``, counted in the time the machine was awake: a Mac that sleeps
/// with its lid closed through a run does not use up its hour.
///
/// The process that takes the run on counts from then by the awake clock of its parts. The time between the run's start
/// and that moment counts whole, as the clock of another process can't tell how much of it the machine slept.
struct AutomationRunBudget: Sendable {
    private let awake: @Sendable () -> Duration
    private let takenAt: Duration
    private let spentBefore: Duration

    /// Starts counting a run in this process.
    ///
    /// - Parameters:
    ///   - run: The run.
    ///   - now: The wall clock's moment, which the time since the run's start is measured to.
    ///   - awake: The awake clock that counts from now on (``AutomationRunnerParts/awake``).
    init(of run: AutomationRun, now: Date, awake: @escaping @Sendable () -> Duration) {
        self.awake = awake
        takenAt = awake()
        spentBefore = .seconds(max(0, now.timeIntervalSince(run.startedAt)))
    }

    /// The awake time the run has taken.
    var spent: Duration {
        spentBefore + (awake() - takenAt)
    }

    /// The awake time the run has left; zero or less once it reached its limit.
    var remaining: Duration {
        AutomationRunner.runLimit - spent
    }
}
