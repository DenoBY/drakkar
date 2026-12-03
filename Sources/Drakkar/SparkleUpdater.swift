import AppKit
import DrakkarModel
import DrakkarState
import Sparkle

/// The app's updater on Sparkle: it checks drakkar.run's appcast, downloads in the background and installs on quit.
///
/// Sparkle's standard window shows an update; a scheduled or quiet check leaves telling the user to Drakkar (Sparkle's
/// gentle reminders), whose notice opens that window. The box "Automatically download and install updates" there is
/// the switch of Settings › General: a change of it comes back as an event.
final class SparkleUpdater: NSObject, AppUpdater {
    var onEvent: ((AppUpdaterEvent) -> Void)?
    private var controller: SPUStandardUpdaterController?
    private var automaticDownloads: NSKeyValueObservation?

    private static let log = DrakkarLog(.system)

    /// Sparkle's updater; before ``start(automatic:)`` there is none.
    private var updater: SPUUpdater? { controller?.updater }

    func start(automatic: Bool) {
        guard controller == nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: self,
            userDriverDelegate: self
        )
        self.controller = controller
        // Before the start, which schedules the first check by these.
        setAutomatic(automatic)
        controller.startUpdater()
        let downloads = \SPUUpdater.automaticallyDownloadsUpdates
        automaticDownloads = controller.updater.observe(downloads, options: [.new]) { [weak self] _, change in
            guard let automatic = change.newValue else { return }
            // Sparkle's settings are its user defaults: a write from another process comes on any thread.
            Task { @MainActor in self?.onEvent?(.automaticChanged(automatic)) }
        }
    }

    func setAutomatic(_ automatic: Bool) {
        guard let updater else { return }
        // Only the changes: each set writes Sparkle's defaults and reschedules its check.
        if updater.automaticallyChecksForUpdates != automatic { updater.automaticallyChecksForUpdates = automatic }
        if updater.automaticallyDownloadsUpdates != automatic { updater.automaticallyDownloadsUpdates = automatic }
    }

    func checkQuietly() {
        updater?.checkForUpdatesInBackground()
    }

    func checkShowingWindows() {
        controller?.checkForUpdates(nil)
    }

    func showUpdate() {
        // A user's check brings the update Sparkle holds to the front, downloaded or not.
        controller?.checkForUpdates(nil)
    }

    /// The menu's Check for Updates….
    @objc func checkForUpdates(_ sender: Any?) {
        checkShowingWindows()
    }

    private func tell(_ event: AppUpdaterEvent, _ call: String) {
        Self.log.debug("Sparkle: \(call)", detail: "\(event)")
        onEvent?(event)
    }
}

extension SparkleUpdater: NSMenuItemValidation {
    /// Check for Updates… is grey until Sparkle starts and while it checks or downloads.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(checkForUpdates(_:)) else { return true }
        return updater?.canCheckForUpdates == true
    }
}

extension SparkleUpdater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        tell(.checking, "may perform check \(updateCheck.rawValue)")
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        tell(.upToDate, "did not find update")
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        tell(.downloading(version: item.displayVersionString), "will download update")
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        tell(.ready(version: item.displayVersionString, quiet: true), "will install update on quit")
        // Sparkle keeps the installation: it installs on quit, or from its window after Restart….
        return false
    }

    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        Self.log.debug("Sparkle: user made choice", detail: "\(choice.rawValue)")
        if choice == .skip { tell(.skipped, "user skipped version") }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let code = (error as NSError).code
        // No update is told by updaterDidNotFindUpdate; a cancelled installation is the user's choice.
        guard code != SUError.noUpdateError.rawValue, code != SUError.installationCanceledError.rawValue else {
            Self.log.debug("Sparkle: aborted", detail: "\(code)")
            return
        }
        Self.log.error("Update failed", error: error)
        tell(.failed, "did abort")
    }

    /// Told after every check, also one the user cancelled in Sparkle's window, which tells nothing else.
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        tell(.cycleEnded, "did finish update cycle \(updateCheck.rawValue)")
    }
}

// Sparkle's standard user driver calls its delegate on the main thread, though its protocol does not say so: the
// conformance checks that at run time.
extension SparkleUpdater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Drakkar tells of an update a scheduled or quiet check found, with its own notice.
    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let version = update.displayVersionString
        let quiet = !handleShowingUpdate
        let event: AppUpdaterEvent =
            state.stage == .notDownloaded
            ? .available(version: version, quiet: quiet) : .ready(version: version, quiet: quiet)
        tell(event, "will show update, stage \(state.stage.rawValue)")
    }

    func standardUserDriverWillFinishUpdateSession() {
        tell(.sessionEnded, "will finish update session")
    }
}
