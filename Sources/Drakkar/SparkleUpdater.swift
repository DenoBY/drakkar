import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import Sparkle

/// The app's updater on Sparkle: it checks drakkar.run's appcast, downloads and installs.
///
/// It shows no window of its own. It is Sparkle's user driver, and passes what Sparkle would show on to Drakkar's
/// update window as events.
///
/// With automatic updates on, Sparkle downloads in the background without telling the driver; the finished download
/// comes to the delegate, which keeps it for Restart now and lets it install on quit. Sparkle checks for nothing newer
/// meanwhile, so ``UpdateWatch`` does, and a newer version replaces the one that waits.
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
    private let appcasts = AppcastReader()
    private lazy var watch = UpdateWatch(
        interval: { [weak self] in self?.checkInterval ?? .seconds(86400) },
        isNewerOut: { [weak self] in await self?.isNewerOut(than: $0) ?? false },
        replace: { [weak self] in self?.replace($0) },
        tryAgain: { [weak self] in self?.checkInBackground() }
    )
    private var replacement = UpdateReplacement()
    /// True from asking Sparkle to end the cycle that holds an installation until it ended: it must not install then.
    private var isLettingGo = false
    /// Puts back the version the user skipped, which cancelling an installation overwrites.
    private var restoreSkipped: (() -> Void)?

    private static let log = DrakkarLog(.system)

    /// Creates an updater that tells `onEvent` without ``start(automatic:onEvent:)``, for a test that calls it as
    /// Sparkle does.
    convenience init(onEvent: @escaping (AppUpdaterEvent) -> Void) {
        self.init()
        self.onEvent = onEvent
    }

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
        watch.setAutomatic(automatic)
        if !automatic { replacement.end() }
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
        case .later:
            endReplacement()
            reply(.dismiss)
        case .skip:
            endReplacement()
            watch.waitsNoMore()
            reply(.skip)
        }
    }

    func cancel() {
        pendingCheck = false
        endReplacement()
        let cancellation = cancellation
        self.cancellation = nil
        cancellation?()
    }

    func restart() {
        watch.pause()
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

    func restartRefused() {
        watch.resume()
    }

    private func runPendingCheck() {
        // The check that goes on with the cancelling is the user's then.
        guard pendingCheck, !replacement.isCancelling, let updater, updater.canCheckForUpdates else { return }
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
        if downloaded, replacement.isCancelling {
            cancelInstallation(of: offer, userAsked: state.userInitiated, reply: reply)
            return
        }
        replacement.foundNewer()
        if downloaded { waits(offer) }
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
        if replacement.isCancelling, (error as NSError).code == SUError.resumeAppcastError.rawValue {
            // The installer quit between the check's two questions to it: the user's check goes on after this cycle.
            pendingCheck = true
            acknowledgement()
            return
        }
        if installing != nil {
            installing = nil
            watch.waitsNoMore()
            Self.log.error("Update installation failed", error: error)
            tell(.installFailed(Self.installProblem(error as NSError)), "installation failed")
            acknowledgement()
            return
        }
        watch.resume()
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
        waits(offer)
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
        replacement.foundNewer()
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
        waits(offer)
        tell(.ready(offer), "background download ready")
        // Drakkar keeps the installation: Restart now runs it; it also installs on quit.
        return true
    }

    /// False makes Sparkle end the cycle that holds an installation without installing it.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        !isLettingGo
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
            watch.waitsNoMore()
            tell(.installFailed(Self.installProblem(error as NSError)), "installation not permitted")
            return
        }
        guard code != SUError.noUpdateError.rawValue, code != SUError.installationCanceledError.rawValue else { return }
        // The driver told the failures of what it showed; a background check fails quietly, and tries again later.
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
        isLettingGo = false
        restoreSkipped?()
        restoreSkipped = nil
        proceed(replacement.cycleEnded(Self.end(of: error as NSError?)))
    }

    /// Forgets the held update quietly, as it does not install: the next check asks Sparkle again.
    private func dropHold(_ held: UpdateOffer) {
        forget()
        tell(.readyWithdrawn(held), "held update dropped: \(held.version)")
    }

    private func forget() {
        watch.waitsNoMore()
        background = nil
        restartWhenReady = false
        retryQuit = nil
    }
}

// MARK: - A newer update in place of the downloaded one

extension SparkleUpdater {
    private func waits(_ offer: UpdateOffer) {
        replacement.end()
        watch.waits(offer)
    }

    private func isNewerOut(than waiting: UpdateOffer) async -> Bool {
        guard let updater, let url = updater.feedURL else { return false }
        do {
            let appcast = try await appcasts.read(url, userAgent: updater.userAgentString)
            let system = ProcessInfo.processInfo.operatingSystemVersion
            let newest = appcast.newest(
                over: waiting.version,
                skipped: UserDefaults.standard.string(forKey: Self.skippedVersionKey),
                system: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
            )
            Self.log.info("Looked for an update newer than \(waiting.version)", detail: newest ?? "none")
            return newest != nil
        } catch {
            Self.log.notice("Appcast not read while an update waits", error: error)
            return false
        }
    }

    private func replace(_ waiting: UpdateOffer) {
        Self.log.notice("Replacing the downloaded update by a newer one", detail: waiting.version)
        replacement.begin()
        installing = nil
        let (installation, reply, retryQuit) = (hold.installation, reply, retryQuit)
        _ = hold.cycleEnded()
        self.reply = nil
        dropHold(waiting)
        // Each ends the cycle that is open, if one is; its end goes on with the replacement.
        if let installation {
            isLettingGo = true
            installation()
        } else if let reply {
            keepSkippedVersion()
            reply(.skip)
        } else if let retryQuit {
            isLettingGo = true
            retryQuit()
        } else {
            proceed(.check(after: .zero))
        }
    }

    private func cancelInstallation(
        of offer: UpdateOffer,
        userAsked: Bool,
        reply: (SPUUserUpdateChoice) -> Void
    ) {
        Self.log.info("Cancelling the installation of the downloaded update", detail: offer.version)
        if userAsked { pendingCheck = true }
        keepSkippedVersion()
        reply(.skip)
    }

    /// Sparkle cancels an installation only as Skip this version does, and records the version as skipped.
    private func keepSkippedVersion() {
        guard restoreSkipped == nil else { return }
        let skipped = UserDefaults.standard.string(forKey: Self.skippedVersionKey)
        restoreSkipped = { UserDefaults.standard.set(skipped, forKey: Self.skippedVersionKey) }
    }

    private func proceed(_ step: UpdateReplacement.Step) {
        switch step {
        case .nothing: runPendingCheck()
        case .check(.zero): checkInBackground()
        case .check(let delay):
            Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, self.replacement.isCancelling else { return }
                self.checkInBackground()
            }
        case .tryLater:
            watch.tryLater()
            // The user's check does not wait: with the installer still there it finds the update downloaded before.
            if pendingCheck, replacement.isCancelling { replacement.end() }
            runPendingCheck()
        }
    }

    private func checkInBackground() {
        guard replacement.isUnderWay, let updater else { return }
        if updater.sessionInProgress {
            watch.tryLater()
        } else if pendingCheck {
            pendingCheck = false
            updater.checkForUpdates()
        } else {
            updater.checkForUpdatesInBackground()
        }
    }

    /// Sparkle's own interval, which its defaults may set to any number.
    private var checkInterval: Duration {
        .seconds(max(60, updater?.updateCheckInterval ?? 86400))
    }

    private func endReplacement() {
        replacement.end()
        watch.triesNoMore()
    }

    private static func end(of error: NSError?) -> UpdateReplacement.End {
        guard let error else { return .quietly }
        switch SUError(rawValue: OSStatus(error.code)) {
        case .resumeAppcastError: return .quietly
        case .downloadError, .appcastError, .appcastParseError: return .notSent
        default: return .settled
        }
    }

    /// Sparkle's own key of the version Skip this version left out.
    private static let skippedVersionKey = "SUSkippedVersion"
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
