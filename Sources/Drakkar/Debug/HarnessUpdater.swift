#if DEBUG
import DrakkarState

/// The updater of the app harness: no Sparkle, only the update state its harness state names.
///
/// `settings-general-update-<state>`: uptodate, checking, downloading, ready, available, failed; local is a build from
/// source, which never starts it. Any other harness state: nothing checked yet.
final class HarnessUpdater: AppUpdater {
    var onEvent: ((AppUpdaterEvent) -> Void)?
    private let shown: AppUpdaterEvent?

    /// The version a harness state shows as running.
    static func version(for state: String) -> String {
        state == "settings-general-update-local" ? "0.0.0" : "0.1.0"
    }

    init(state: String) {
        let newer = "0.2.0"
        shown =
            switch state {
            case "settings-general-update-uptodate": .upToDate
            case "settings-general-update-checking": .checking
            case "settings-general-update-downloading": .downloading(version: newer)
            case "settings-general-update-ready": .ready(version: newer, quiet: false)
            case "settings-general-update-available": .available(version: newer, quiet: false)
            case "settings-general-update-failed": .failed
            default: nil
            }
    }

    func start(automatic: Bool) {
        if let shown { onEvent?(shown) }
    }

    func setAutomatic(_ automatic: Bool) {}
    func checkQuietly() {}
    func checkShowingWindows() {}
    func showUpdate() {}
}
#endif
