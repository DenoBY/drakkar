import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Sparkle

/// The app's updater on Sparkle: it checks drakkar.run's appcast, downloads and installs.
///
/// It shows no window of its own. It is Sparkle's user driver, and passes what Sparkle would show on to Drakkar's
/// update window as events.
///
/// With automatic updates on, Sparkle downloads in the background without telling the driver; the finished download
/// comes to the delegate, which keeps it for Restart now and lets it install on quit.
final class SparkleUpdater: NSObject, AppUpdater {
    private var onEvent: ((AppUpdaterEvent) -> Void)?
    private var updater: SPUUpdater?
    private var canCheck: NSKeyValueObservation?
    private var automatic = false

    /// The answer Sparkle waits for: to the update it found, or to a downloaded one ready to restart.
    private var reply: ((SPUUserUpdateChoice) -> Void)?
    /// The update found in this session, and whether it was downloaded already.
    private var found: (offer: UpdateOffer, downloaded: Bool)?
    /// Stops the check or the download that runs in this session.
    private var cancellation: (() -> Void)?
    /// True while Sparkle shows a session through the driver: a check the user asked for, or an update found.
    private var showing = false
    /// True from the start of a session's download until it unpacks: a failure then is the download's.
    private var downloading = false
    /// A background download Sparkle got ready, held for Restart now until its update cycle ends.
    private var hold = UpdateHold()
    /// The update a background download fetches, or fetched.
    private var background: UpdateOffer?
    /// True once the user chose to restart: Sparkle's next question about the download is answered at once.
    private var restartWhenReady = false
    /// Asks Sparkle to quit the app again, when the quit for the update was refused.
    private var retryQuit: (() -> Void)?
    /// A check the user asked for while Sparkle was busy with a background one: it runs once Sparkle is free.
    private var pendingCheck = false
    /// The update whose installation the user started, until its update cycle ends: a failure then is the
    /// installation's.
    private var installing: UpdateOffer?

    private static let log = DrakkarLog(.system)

    func start(automatic: Bool, onEvent: @escaping (AppUpdaterEvent) -> Void) {
        guard updater == nil else { return }
        self.onEvent = onEvent
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        self.updater = updater
        // Before the start, which schedules the first check by these.
        setAutomatic(automatic)
        do {
            try updater.start()
        } catch {
            Self.log.error("Updater not started", error: error)
            return
        }
        canCheck = updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, change in
            guard change.newValue == true else { return }
            // KVO of Sparkle's own properties comes on the main thread, where Sparkle sets them.
            MainActor.assumeIsolated { self?.runPendingCheck() }
        }
    }

    func setAutomatic(_ automatic: Bool) {
        self.automatic = automatic
        guard let updater else { return }
        // Only the changes: each set writes Sparkle's defaults and reschedules its check.
        if updater.automaticallyChecksForUpdates != automatic { updater.automaticallyChecksForUpdates = automatic }
        if updater.automaticallyDownloadsUpdates != automatic { updater.automaticallyDownloadsUpdates = automatic }
    }

    func check() {
        guard let updater else { return }
        if let ready = hold.ready {
            tell(.ready(ready), "check: background download is ready")
            return
        }
        if let background, !showing, !updater.canCheckForUpdates {
            tell(.downloadingInBackground(background), "check: background download runs")
            return
        }
        if let found, reply != nil {
            tell(.found(found.offer, downloaded: found.downloaded, userAsked: true), "check: update shown")
            return
        }
        guard updater.canCheckForUpdates else {
            Self.log.debug("Sparkle: check waits for the background check")
            pendingCheck = true
            return
        }
        updater.checkForUpdates()
    }

    func choose(_ choice: UpdateChoice) {
        guard let reply else { return }
        self.reply = nil
        switch choice {
        case .install:
            if let found, found.downloaded { installing = found.offer }
            reply(.install)
        case .later: reply(.dismiss)
        case .skip: reply(.skip)
        }
    }

    func cancel() {
        pendingCheck = false
        let cancellation = cancellation
        self.cancellation = nil
        cancellation?()
    }

    func restart() {
        if let held = hold.offer, let installNow = hold.takeInstallation() {
            background = nil
            installing = held
            installNow()
            return
        }
        restartWhenReady = true
        if let reply {
            installing = found?.offer
            self.reply = nil
            reply(.install)
        } else if let retryQuit {
            retryQuit()
        } else {
            // Later let the session go: a check resumes the downloaded update, and its question is answered at once.
            check()
        }
    }

    private func runPendingCheck() {
        guard pendingCheck, let updater, updater.canCheckForUpdates else { return }
        pendingCheck = false
        updater.checkForUpdates()
    }

    private func tell(_ event: AppUpdaterEvent, _ call: String) {
        Self.log.debug("Sparkle: \(call)")
        onEvent?(event)
    }

    /// What Drakkar shows of an appcast item.
    private static func offer(_ item: SUAppcastItem) -> UpdateOffer {
        UpdateOffer(
            version: item.displayVersionString,
            notes: ReleaseNotes(
                appcastDescription: item.itemDescription ?? "",
                isPlainText: item.itemDescriptionFormat == "plain-text"
            ),
            size: item.contentLength > 0 ? Int64(item.contentLength) : nil,
            date: item.date
        )
    }
}

// MARK: - The user driver

extension SparkleUpdater: SPUUserDriver {
    func show(
        _ request: SPUUpdatePermissionRequest,
        reply: @escaping (SUUpdatePermissionResponse) -> Void
    ) {
        // The bundle turns automatic checks on, so Sparkle has no question; the switch of Settings › General answers.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: automatic, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        showing = true
        self.cancellation = cancellation
        guard !restartWhenReady else { return }
        tell(.checking, "user check started")
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        showing = true
        cancellation = nil
        let offer = Self.offer(appcastItem)
        let downloaded = state.stage != .notDownloaded
        found = (offer, downloaded)
        if downloaded, restartWhenReady {
            reply(.install)
            return
        }
        self.reply = reply
        tell(
            .found(offer, downloaded: downloaded, userAsked: state.userInitiated),
            "update found, stage \(state.stage.rawValue)"
        )
    }

    // The appcast carries its notes in the item: none are linked to download.
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        cancellation = nil
        tell(.upToDate, "no update")
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let stage: UpdateFailure.Stage = downloading ? .download : .check
        restartWhenReady = false
        cancellation = nil
        downloading = false
        if installing != nil {
            installing = nil
            Self.log.error("Update installation failed", error: error)
            tell(.installFailed(Self.installProblem(error as NSError)), "installation failed")
            acknowledgement()
            return
        }
        Self.log.error("Update failed", error: error)
        tell(.failed(UpdateFailure(stage, reason: Self.reason(error as NSError, stage: stage))), "error")
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        self.cancellation = cancellation
        downloading = true
        tell(.downloadStarted(expected: found?.offer.size), "download started")
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        guard expectedContentLength > 0 else { return }
        tell(.downloadSize(Int64(expectedContentLength)), "download size")
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        onEvent?(.downloaded(bytes: Int64(length)))
    }

    func showDownloadDidStartExtractingUpdate() {
        downloading = false
        cancellation = nil
        installing = found?.offer
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if restartWhenReady {
            reply(.install)
            return
        }
        self.reply = reply
        guard let offer = found?.offer else { return }
        found = (offer, true)
        tell(.ready(offer), "ready to restart")
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        retryQuit = applicationTerminated ? nil : retryTerminatingApplication
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    /// The user checked while an update is shown: Drakkar's window brings it forward by itself.
    func showUpdateInFocus() {
        guard let found, reply != nil else { return }
        tell(.found(found.offer, downloaded: found.downloaded, userAsked: true), "update in focus")
    }

    func dismissUpdateInstallation() {
        restartWhenReady = false
        retryQuit = nil
        showing = false
        downloading = false
        reply = nil
        found = nil
        cancellation = nil
        tell(.sessionEnded, "session ended")
    }
}

// MARK: - The delegate

extension SparkleUpdater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        // The driver shows every download it runs; one it does not show is Sparkle's in the background.
        guard !showing else { return }
        let offer = Self.offer(item)
        background = offer
        tell(.downloadingInBackground(offer), "background download started")
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let offer = Self.offer(item)
        background = offer
        hold.hold(offer, installNow: immediateInstallHandler)
        tell(.ready(offer), "background download ready")
        // Drakkar keeps the installation: Restart now runs it; it also installs on quit.
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let code = (error as NSError).code
        if let held = hold.cycleEnded() {
            Self.log.error("Held update installation failed", error: error, context: held.version)
            if installing != nil {
                installing = nil
                forget()
                tell(.installFailed(Self.installProblem(error as NSError)), "held installation failed: \(held.version)")
                return
            }
            dropHold(held)
            return
        }
        // Sparkle shows no error when the user turned down macOS's question for permission to install.
        if code == SUError.installationCanceledError.rawValue, installing != nil {
            installing = nil
            tell(.installFailed(Self.installProblem(error as NSError)), "installation not permitted")
            return
        }
        guard code != SUError.noUpdateError.rawValue, code != SUError.installationCanceledError.rawValue else { return }
        // The driver told the failures of what it showed; a background check fails quietly, and tries again tomorrow.
        guard let offer = background, !showing else {
            Self.log.notice("Background update check failed", detail: "\(code)")
            return
        }
        background = nil
        Self.log.error("Background update download failed", error: error)
        tell(
            .failed(UpdateFailure(.download, reason: Self.reason(error as NSError, stage: .download))),
            "background download failed: \(offer.version)"
        )
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        Self.log.debug("Sparkle: update cycle \(updateCheck.rawValue) finished")
        installing = nil
        if let held = hold.cycleEnded() {
            Self.log.notice("Held update installation ended", detail: held.version)
            dropHold(held)
        }
        runPendingCheck()
    }

    /// Forgets the held update quietly, as its cycle ended without installing: the next check asks Sparkle again.
    private func dropHold(_ held: UpdateOffer) {
        forget()
        tell(.readyWithdrawn(held), "held update dropped: \(held.version)")
    }

    private func forget() {
        background = nil
        restartWhenReady = false
        retryQuit = nil
    }
}

// MARK: - Reasons

extension SparkleUpdater {
    /// Why a check or a download failed, in the words of the update window: a sentence for a check, the end of one
    /// for a download.
    static func reason(_ error: NSError, stage: UpdateFailure.Stage) -> String {
        let chain = Array(sequence(first: error) { $0.userInfo[NSUnderlyingErrorKey] as? NSError })
        let network = chain.first { $0.domain == NSURLErrorDomain }
        switch stage {
        case .check: return checkReason(network)
        case .download: return downloadReason(error, chain: chain, network: network)
        }
    }

    private static let offline = [
        NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff,
    ]

    private static func checkReason(_ network: NSError?) -> String {
        guard let network else { return "drakkar.run sent an update list Drakkar could not read." }
        if offline.contains(network.code) { return "drakkar.run did not answer: this Mac is offline." }
        if network.code == NSURLErrorTimedOut { return "drakkar.run did not answer in time." }
        return "drakkar.run did not answer."
    }

    private static func downloadReason(_ error: NSError, chain: [NSError], network: NSError?) -> String {
        if let network {
            if offline.contains(network.code) { return "this Mac went offline." }
            if network.code == NSURLErrorTimedOut { return "drakkar.run stopped answering." }
            return "the connection was lost."
        }
        let outOfSpace = chain.contains {
            ($0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteOutOfSpaceError)
                || ($0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC))
        }
        if outOfSpace { return "this Mac is out of disk space." }
        let unsigned = [SUError.signatureError, SUError.validationError].map { Int($0.rawValue) }
        if unsigned.contains(error.code) { return "its signature did not match, so Drakkar did not keep it." }
        if error.code == SUError.downloadError.rawValue { return "drakkar.run did not send it." }
        return ErrorText.of(error)
    }

    /// Why an installation stopped: macOS's permission, a damaged download, or the updater's words.
    static func installProblem(_ error: NSError, app: URL = Bundle.main.bundleURL) -> InstallProblem {
        let chain = Array(sequence(first: error) { $0.userInfo[NSUnderlyingErrorKey] as? NSError })
        let folder = app.deletingLastPathComponent().path(percentEncoded: false)
        let sparkle = Set(chain.filter { $0.domain == SUSparkleErrorDomain }.map(\.code))
        let refused = chain.contains {
            ($0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteNoPermissionError)
                || ($0.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains($0.code))
        }
        // Sparkle asks macOS for permission to start its installer when Drakkar's folder is not writable; a refusal
        // other than Cancel comes as a plain installation error.
        let unwritable =
            error.code == SUError.installationError.rawValue
            && !FileManager.default.isWritableFile(atPath: folder)
        let permission = [SUError.installationCanceledError, .installationWriteNoPermissionError]
            .map { Int($0.rawValue) }
        if refused || unwritable || !sparkle.isDisjoint(with: permission) { return .noPermission(folder: folder) }
        let damaged = [SUError.unarchivingError, .signatureError, .validationError].map { Int($0.rawValue) }
        if !sparkle.isDisjoint(with: damaged) { return .damaged }
        return .other(ErrorText.of(error))
    }
}
