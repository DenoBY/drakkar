#if DEBUG
import DrakkarState

/// The updater of the app harness: no Sparkle, only the update state its harness state names.
///
/// `settings-general-update-<state>`: uptodate, checking, downloading, ready, available, failed; local is a build from
/// source, which never starts it. Any other harness state: nothing checked yet.
final class HarnessUpdater: AppUpdater {
    private var onEvent: ((AppUpdaterEvent) -> Void)?
    private let shown: [AppUpdaterEvent]

    /// The version a harness state shows as running.
    static func version(for state: String) -> String {
        state == "settings-general-update-local" ? "0.0.0" : "0.1.0"
    }

    init(state: String) {
        let newer = UpdateSample.offer("0.2.0")
        shown =
            switch state {
            case "settings-general-update-uptodate": [.upToDate]
            case "settings-general-update-checking": [.checking]
            case "settings-general-update-downloading":
                [
                    .downloadingInBackground(newer), .downloadStarted(expected: newer.size),
                    .downloaded(bytes: 76_200_000),
                ]
            case "settings-general-update-ready": [.ready(newer)]
            case "settings-general-update-available": [.found(newer, downloaded: false, userAsked: true)]
            case "settings-general-update-failed":
                [.failed(UpdateFailure(.check, reason: "drakkar.run did not answer: this Mac is offline."))]
            default: []
            }
    }

    func start(automatic: Bool, onEvent: @escaping (AppUpdaterEvent) -> Void) {
        self.onEvent = onEvent
        shown.forEach { onEvent($0) }
    }

    func setAutomatic(_ automatic: Bool) {}
    func check() {}
    func choose(_ choice: UpdateChoice) {}
    func cancel() {}
    func restart() {}
    func restartRefused() {}
}
#endif
