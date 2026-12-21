#if DEBUG
import DrakkarState

/// The updater of a scenario that plays an update: it records what the app asks of it, and the scenario plays what
/// Sparkle would tell (``play(_:)``) for things the user has no window for, such as drakkar.run's answer.
final class PlayedUpdater: AppUpdater {
    /// The version the app says runs.
    static let installed = "0.1.2"

    private(set) var onEvent: ((AppUpdaterEvent) -> Void)?
    private(set) var checks = 0
    private(set) var choices: [UpdateChoice] = []
    private(set) var cancels = 0
    private(set) var restarts = 0
    /// Each switch the app passed, the one at start first.
    private(set) var automatic: [Bool] = []

    func start(automatic: Bool, onEvent: @escaping (AppUpdaterEvent) -> Void) {
        self.onEvent = onEvent
        self.automatic.append(automatic)
    }
    func setAutomatic(_ automatic: Bool) { self.automatic.append(automatic) }

    func check() {
        checks += 1
        play(.checking)
    }

    func choose(_ choice: UpdateChoice) { choices.append(choice) }
    func cancel() { cancels += 1 }
    func restart() { restarts += 1 }
    func restartRefused() {}

    /// Tells the app `events`, as Sparkle would.
    func play(_ events: AppUpdaterEvent...) {
        events.forEach { onEvent?($0) }
    }
}
#endif
