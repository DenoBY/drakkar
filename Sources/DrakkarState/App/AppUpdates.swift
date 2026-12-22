import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// The app's updater as the update store drives it: Sparkle in the app, a stand-in in tests and harnesses.
///
/// It shows no window of its own: what it does comes back as ``AppUpdaterEvent``s to the receiver ``start(automatic:onEvent:)``
/// takes, and Drakkar's update window shows them.
package protocol AppUpdater: AnyObject {
    /// Starts the updater: with `automatic` it checks once a day and downloads a newer version in the background.
    ///
    /// - Parameters:
    ///   - automatic: Whether it checks once a day and downloads a newer version in the background.
    ///   - onEvent: Receives what the updater does from now on.
    func start(automatic: Bool, onEvent: @escaping (AppUpdaterEvent) -> Void)
    /// Turns the daily check and the background download on or off.
    func setAutomatic(_ automatic: Bool)
    /// Checks now, as the user asked: what it finds, or why it could not, comes back as events.
    func check()
    /// Answers the update found or downloaded.
    func choose(_ choice: UpdateChoice)
    /// Stops the check or the download that runs.
    func cancel()
    /// Installs the downloaded update and relaunches Drakkar.
    func restart()
    /// The quit ``restart()`` started was refused: the update waits on.
    func restartRefused()
}

/// The user's answer to an update the updater found.
package enum UpdateChoice: Sendable, Hashable {
    /// Download it, or install a downloaded one.
    case install
    /// Not now: a downloaded update still installs when Drakkar quits.
    case later
    /// Never offer this version again.
    case skip
}

/// What the updater tells the update store.
package enum AppUpdaterEvent: Sendable, Hashable {
    /// A check the user asked for started.
    case checking
    /// The check found nothing newer.
    case upToDate
    /// A newer version was found; `downloaded` once it waits for a restart, `userAsked` for the user's own check.
    case found(UpdateOffer, downloaded: Bool, userAsked: Bool)
    /// The update found started downloading in the background, without telling its progress.
    case downloadingInBackground(UpdateOffer)
    /// The download started; `expected` bytes when known.
    case downloadStarted(expected: Int64?)
    /// The download learned its size.
    case downloadSize(Int64)
    /// `bytes` more arrived.
    case downloaded(bytes: Int64)
    /// The update is downloaded and checked: a restart installs it, and so does quitting.
    case ready(UpdateOffer)
    /// The update told ready no longer is, as its installation ended without installing or a newer one replaces it: the
    /// next check asks again.
    case readyWithdrawn(UpdateOffer)
    /// The check or the download failed.
    case failed(UpdateFailure)
    /// The installation of the downloaded update stopped: the updater no longer has the download.
    case installFailed(InstallProblem)
    /// The updater no longer waits for an answer to the update it found.
    case sessionEnded
}

/// Why the updater stopped.
package struct UpdateFailure: Sendable, Hashable {
    package enum Stage: Sendable, Hashable {
        case check
        case download
    }

    package var stage: Stage
    /// Why, in the update window's words.
    ///
    /// A whole sentence for a check, such as `drakkar.run did not answer: this Mac is offline.`; the end of one for a
    /// download, such as `the connection was lost.`
    package var reason: String

    package init(_ stage: Stage, reason: String) {
        self.stage = stage
        self.reason = reason
    }

    /// Returns the sentence of a download that stopped.
    ///
    /// Such as `The download stopped at 76.2 MB of 141.4 MB: the connection was lost.`
    ///
    /// - Parameters:
    ///   - progress: How far it got, when the updater told it.
    ///   - reason: Why, such as `the connection was lost.`
    /// - Returns: What the update window and the notice say.
    package static func downloadStopped(at progress: UpdateProgress?, because reason: String) -> String {
        guard let progress, UpdateProgress.megabytes(progress.received) != UpdateProgress.megabytes(0) else {
            return "The download stopped: \(reason)"
        }
        return "The download stopped at \(progress.text): \(reason)"
    }
}

/// Why the installation of a downloaded update stopped.
///
/// Sparkle forgets the download of an installation that stopped, so Retry always downloads it again.
package enum InstallProblem: Sendable, Hashable {
    /// macOS did not let Drakkar replace itself in `folder`, as when its password was not given.
    case noPermission(folder: String)
    /// The downloaded update did not unpack, or its signature did not match.
    case damaged
    /// Anything else, the end of a sentence in the updater's words.
    case other(String)

    /// The sentence the update window shows in its red box.
    package var sentence: String {
        switch self {
        case .noPermission(let folder):
            "The installation stopped: macOS did not let Drakkar replace itself in \(folder)."
        case .damaged: "The installation stopped: the downloaded update is damaged."
        case .other(let reason): "The installation stopped: \(reason)"
        }
    }

    /// What Retry does.
    package var retry: String {
        switch self {
        case .noPermission: "Retry downloads it again, then macOS asks for permission again."
        case .damaged, .other: "Retry downloads it again."
        }
    }
}

/// A newer Drakkar the updater found: its version and what changed.
package struct UpdateOffer: Sendable, Hashable {
    package var version: String
    package var notes: ReleaseNotes
    /// Size of the download in bytes; `nil` when the appcast does not say.
    package var size: Int64?
    /// The release date.
    package var date: Date?

    package init(version: String, notes: ReleaseNotes, size: Int64? = nil, date: Date? = nil) {
        self.version = version
        self.notes = notes
        self.size = size
        self.date = date
    }
}

/// How far a download got.
package struct UpdateProgress: Sendable, Hashable {
    package var received: Int64
    /// The whole download in bytes; `nil` while unknown.
    package var expected: Int64?

    package init(received: Int64, expected: Int64?) {
        self.received = received
        self.expected = expected
    }

    /// From 0 to 1; `nil` while the size is unknown.
    package var fraction: Double? {
        guard let expected, expected > 0 else { return nil }
        return min(1, Double(received) / Double(expected))
    }

    /// `76.2 MB of 141.4 MB`, or `76.2 MB` while the size is unknown.
    package var text: String {
        let got = Self.megabytes(received)
        return expected.map { "\(got) of \(Self.megabytes($0))" } ?? got
    }

    /// `141.4 MB`.
    package static func megabytes(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }
}

/// What the update window and Settings › General show: the update the updater works on and how far it got.
package enum UpdatePhase: Sendable, Hashable {
    /// Nothing checked in this run.
    case idle
    case checking
    case upToDate
    /// Found and not downloaded.
    case available(UpdateOffer)
    /// Downloading; `nil` progress while the updater downloads in the background without telling it.
    case downloading(UpdateOffer, UpdateProgress?)
    /// Downloaded: a restart installs it, and so does quitting.
    case ready(UpdateOffer)
    case checkFailed(reason: String)
    case downloadFailed(UpdateOffer, reason: String, progress: UpdateProgress?)
    /// Downloaded, and its installation stopped.
    case installFailed(UpdateOffer, InstallProblem)

    /// The update the phase is about.
    package var offer: UpdateOffer? {
        switch self {
        case .available(let offer), .downloading(let offer, _), .ready(let offer), .downloadFailed(let offer, _, _),
            .installFailed(let offer, _):
            offer
        case .idle, .checking, .upToDate, .checkFailed: nil
        }
    }
}

extension UpdatePhase {
    /// The phase after `event` told how a download moved: its start, its size or bytes that arrived; any other phase
    /// stays as it is.
    package func progressed(by event: AppUpdaterEvent) -> UpdatePhase {
        guard case .downloading(let offer, let progress) = self else { return self }
        var current = progress ?? UpdateProgress(received: 0, expected: offer.size)
        switch event {
        case .downloadStarted(let expected): current = UpdateProgress(received: 0, expected: expected ?? offer.size)
        case .downloadSize(let size): current.expected = size
        case .downloaded(let bytes): current.received += bytes
        default: return self
        }
        return .downloading(offer, current)
    }

    /// The phase `failure` leaves after `phase`: a download's says how far it got, and a check's, or a download's
    /// with no update in hand, is a check that failed.
    package static func failed(_ failure: UpdateFailure, from phase: UpdatePhase) -> UpdatePhase {
        guard failure.stage == .download, let offer = phase.offer else { return .checkFailed(reason: failure.reason) }
        var progress: UpdateProgress?
        if case .downloading(_, let shown) = phase { progress = shown }
        let sentence = UpdateFailure.downloadStopped(at: progress, because: failure.reason)
        return .downloadFailed(offer, reason: sentence, progress: progress)
    }
}

/// A notice of an update: downloaded, found, or a background download that failed.
package struct UpdateNotice: Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        /// Downloaded: Restart now, or it installs on quit.
        case ready
        /// Found while automatic updates are off: Install… opens the update window.
        case available
        /// The background download stopped, for `reason`.
        case downloadFailed(reason: String)
    }

    package var kind: Kind
    package var offer: UpdateOffer

    package init(_ kind: Kind, offer: UpdateOffer) {
        self.kind = kind
        self.offer = offer
    }

    /// `Drakkar 0.2.0 is ready`, `is available`, or `Could not download Drakkar 0.2.0`.
    package var title: String {
        switch kind {
        case .ready: "Drakkar \(offer.version) is ready"
        case .available: "Drakkar \(offer.version) is available"
        case .downloadFailed: "Could not download Drakkar \(offer.version)"
        }
    }

    /// The first change of the release, or why the download failed.
    package var detail: String? {
        switch kind {
        case .ready, .available: offer.notes.lines.first
        case .downloadFailed(let reason): reason
        }
    }

    /// How many changes the first one leaves out: the `+1 more` after it.
    package var moreChanges: Int {
        switch kind {
        case .ready, .available: max(0, offer.notes.lines.count - 1)
        case .downloadFailed: 0
        }
    }
}

/// Updates of the app: drives the updater by Settings › General's switch and the update window, keeps what it tells,
/// and tells the user of a newer version the window does not show.
///
/// A local build (version `0.0.0`) never starts the updater: an update would replace what the user built from
/// source. Without an updater nothing is checked.
@Observable
package final class AppUpdates {
    /// Version of the running app, from the bundle.
    package let currentVersion: String
    package private(set) var phase: UpdatePhase = .idle {
        didSet { followDownload() }
    }
    /// True while the update window is up; the UI shows and hides it by this.
    package private(set) var isWindowShown = false {
        didSet { followDownload() }
    }
    /// True once the user chose to restart into the update: quitting for it asks nothing more.
    package private(set) var isRestarting = false
    /// Counts the requests to show the window: the UI brings it forward on each, also while it is up.
    package private(set) var windowRequests = 0

    @ObservationIgnored private let updater: (any AppUpdater)?
    @ObservationIgnored private let app: any AppUpdatesApp
    /// The switch as the updater last heard it; `nil` before ``start()``.
    @ObservationIgnored private var told: Bool?
    @ObservationIgnored private var stopped = false
    /// True while the updater waits for the user's answer to the update found.
    @ObservationIgnored private var awaitsChoice = false
    /// The phase before the check now running, back when the user cancels it.
    @ObservationIgnored private var beforeCheck: UpdatePhase = .idle
    /// The version a Retry downloads as soon as the check finds it again.
    @ObservationIgnored private var installWhenFound: String?
    /// The notice of an update now up, taken back once the user answered the update another way.
    @ObservationIgnored private var notice: (id: UUID, notice: UpdateNotice)?
    /// The corner's activity of the download under way.
    @ObservationIgnored private var download: DownloadActivity?

    private static let log = DrakkarLog(.system)

    /// Creates the store; ``start()`` starts the updater, `nil` for none.
    package init(updater: (any AppUpdater)?, currentVersion: String, app: AppStore) {
        self.updater = updater
        self.currentVersion = currentVersion
        self.app = app
    }

    /// True for a build from source, which has no version: it is never updated.
    package var isLocalBuild: Bool { Self.isLocalBuild(currentVersion) }

    /// True when `version` is that of a build from source.
    package static func isLocalBuild(_ version: String) -> Bool {
        DrakkarBuild.isLocal(version)
    }

    /// True once the updater runs: the menu's Check for Updates… works.
    package var isAvailable: Bool { !isLocalBuild && told != nil && updater != nil }

    /// Starts the updater with the switch of Settings › General, and passes it each change of the switch.
    package func start() {
        guard let updater, !isLocalBuild, told == nil, !stopped else { return }
        let automatic = app.settings.checkForUpdates
        told = automatic
        updater.start(automatic: automatic) { [weak self] event in self?.take(event) }
        followSwitch()
    }

    /// Stops passing the switch to the updater, as the app quits.
    package func stop() {
        stopped = true
    }

    // MARK: - The user's actions

    /// Opens the update window on the update in hand, or checks for one: the menu's Check for Updates… and Settings ›
    /// General's Check now.
    package func checkForUpdates() {
        guard isAvailable else { return }
        isWindowShown = true
        windowRequests += 1
        switch phase {
        case .downloading, .ready, .downloadFailed, .installFailed: return
        case .available where awaitsChoice: return
        default: break
        }
        checkStarted()
        updater?.check()
    }

    /// Opens the update window on the update a notice or Settings › General names: Install… and Restart….
    package func showWindow() {
        checkForUpdates()
    }

    /// Closes the update window; a download in it goes on.
    package func hideWindow() {
        isWindowShown = false
    }

    /// Downloads the update found, as Install update does.
    package func install() {
        guard case .available(let offer) = phase else { return }
        takeBackNotice()
        if awaitsChoice {
            awaitsChoice = false
            phase = .downloading(offer, UpdateProgress(received: 0, expected: offer.size))
            updater?.choose(.install)
        } else {
            retryDownload(offer)
        }
    }

    /// Leaves the update for now: a downloaded one installs when Drakkar quits.
    package func later() {
        isWindowShown = false
        answer(.later)
    }

    /// Never offers this version again.
    package func skip() {
        isWindowShown = false
        takeBackNotice()
        answer(.skip)
        phase = .upToDate
    }

    /// Stops the check or the download in the window, and closes it.
    package func cancel() {
        isWindowShown = false
        switch phase {
        case .checking:
            phase = beforeCheck
            installWhenFound = nil
        case .downloading(let offer, let progress) where progress != nil:
            phase = .available(offer)
            awaitsChoice = false
        default: return
        }
        updater?.cancel()
    }

    /// Checks or downloads again after a failure.
    package func retry() {
        switch phase {
        case .checkFailed:
            phase = .checking
            updater?.check()
        case .downloadFailed(let offer, _, _):
            takeBackNotice()
            retryDownload(offer)
        case .installFailed(let offer, _):
            retryDownload(offer)
        default: break
        }
    }

    /// Installs the downloaded update and relaunches Drakkar: the user already confirmed stopping busy agents.
    package func restart() {
        guard case .ready = phase else { return }
        Self.log.notice("Restarting to install the update")
        takeBackNotice()
        isRestarting = true
        awaitsChoice = false
        updater?.restart()
    }

    /// The quit the update started was refused, as by an edit the user kept: the next quit asks as ever.
    package func restartRefused() {
        guard isRestarting else { return }
        isRestarting = false
        updater?.restartRefused()
    }

    /// Turns automatic updates on or off: the update window's box is Settings › General's switch.
    package func setAutomatic(_ automatic: Bool) {
        guard app.settings.checkForUpdates != automatic else { return }
        var updated = app.settings
        updated.checkForUpdates = automatic
        app.settingsApp.saveSoon(updated)
    }

    private func answer(_ choice: UpdateChoice) {
        guard awaitsChoice else { return }
        awaitsChoice = false
        updater?.choose(choice)
    }

    private func retryDownload(_ offer: UpdateOffer) {
        installWhenFound = offer.version
        phase = .downloading(offer, UpdateProgress(received: 0, expected: offer.size))
        updater?.check()
    }

    private func followSwitch() {
        guard !stopped else { return }
        let automatic = withObservationTracking {
            app.settings.checkForUpdates
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSwitch() }
        }
        guard automatic != told else { return }
        told = automatic
        updater?.setAutomatic(automatic)
    }

    // MARK: - What the updater tells

    // swiftlint:disable:next cyclomatic_complexity
    private func take(_ event: AppUpdaterEvent) {
        switch event {
        case .checking:
            // A Retry of a download checks on its way: the window keeps showing the download.
            if installWhenFound == nil { checkStarted() }
        case .upToDate:
            installWhenFound = nil
            phase = .upToDate
        case .found(let offer, let downloaded, let userAsked):
            found(offer, downloaded: downloaded, userAsked: userAsked)
        case .downloadingInBackground(let offer): phase = .downloading(offer, nil)
        case .downloadStarted, .downloadSize, .downloaded: progressed(event)
        case .ready(let offer): ready(offer)
        case .readyWithdrawn(let offer): readyWithdrawn(offer)
        case .failed(let failure): failed(failure)
        case .installFailed(let problem): installFailed(problem)
        case .sessionEnded: sessionEnded()
        }
    }

    private func found(_ offer: UpdateOffer, downloaded: Bool, userAsked: Bool) {
        awaitsChoice = true
        if downloaded {
            phase = .ready(offer)
            if !userAsked { tell(UpdateNotice(.ready, offer: offer)) }
            return
        }
        if installWhenFound == offer.version {
            installWhenFound = nil
            phase = .available(offer)
            install()
            return
        }
        installWhenFound = nil
        phase = .available(offer)
        if !userAsked { tell(UpdateNotice(.available, offer: offer)) }
    }

    private func checkStarted() {
        if phase != .checking { beforeCheck = phase }
        phase = .checking
    }

    private func progressed(_ event: AppUpdaterEvent) {
        phase = phase.progressed(by: event)
    }

    private func ready(_ offer: UpdateOffer) {
        let wasShown: Bool =
            if case .ready(let shown) = phase { shown.version == offer.version } else { false }
        phase = .ready(offer)
        awaitsChoice = true
        guard !wasShown else { return }
        tell(UpdateNotice(.ready, offer: offer))
    }

    /// Leaves the update told ready quietly, with no window left on it: the next check asks the updater.
    private func readyWithdrawn(_ offer: UpdateOffer) {
        guard case .ready(let shown) = phase, shown.version == offer.version else { return }
        awaitsChoice = false
        isRestarting = false
        isWindowShown = false
        if case .ready = notice?.notice.kind { takeBackNotice() }
        phase = .idle
    }

    private func failed(_ failure: UpdateFailure) {
        installWhenFound = nil
        awaitsChoice = false
        isRestarting = false
        phase = .failed(failure, from: phase)
        if case .downloadFailed(let offer, let sentence, _) = phase {
            tell(UpdateNotice(.downloadFailed(reason: sentence), offer: offer))
        }
    }

    /// Shows why the installation the user started stopped, in the window, over the notice of the update ready.
    private func installFailed(_ problem: InstallProblem) {
        installWhenFound = nil
        awaitsChoice = false
        isRestarting = false
        guard let offer = phase.offer else { return }
        takeBackNotice()
        phase = .installFailed(offer, problem)
        isWindowShown = true
        windowRequests += 1
    }

    private func sessionEnded() {
        awaitsChoice = false
        if case .available = notice?.notice.kind { takeBackNotice() }
    }

    /// Posts `told` unless the update window shows it already, in place of the notice of the update before.
    private func tell(_ told: UpdateNotice) {
        guard !isWindowShown, notice?.notice != told else { return }
        takeBackNotice()
        let id = app.noticeCenter.post(.update(told), category: .app, in: app.appNoticeWindow)
        notice = (id, told)
    }

    private func takeBackNotice() {
        guard let notice else { return }
        self.notice = nil
        app.noticeCenter.withdraw(notice.id)
    }

    // MARK: - The download in the status bar

    /// Keeps a background activity for the download under way, out of the corner while the update window shows it; it
    /// ends however the download did, and the notices or the window tell the rest.
    private func followDownload() {
        guard case .downloading(let offer, let progress) = phase else {
            endDownload()
            return
        }
        let manual = progress != nil
        if let download, download.version != offer.version || download.manual != manual { endDownload() }
        let detail = Self.downloadDetail(offer, progress)
        let share = progress?.fraction.map(ActivityProgress.share)
        if let download {
            download.handle.update {
                $0.detail = detail
                $0.progress = share
                $0.isShownElsewhere = isWindowShown
            }
            return
        }
        let handle = app.activities.begin(
            "Downloading Drakkar \(offer.version)",
            on: .thisMac,
            detail: detail,
            progress: share,
            by: manual ? .user : .automatic,
            afterQuit: .startsOver,
            // A background download has nothing to cancel it by, in the window as here.
            cancel: manual
                ? ActivityCancel(title: "Download of Drakkar \(offer.version) cancelled") { [weak self] in
                    self?.cancel()
                }
                : nil,
            reopen: { [weak self] in self?.showWindow() },
            isShownElsewhere: isWindowShown,
            asksBeforeQuit: false
        )
        download = DownloadActivity(version: offer.version, manual: manual, handle: handle)
    }

    private func endDownload() {
        download?.handle.end()
        download = nil
    }

    /// `51.3 MB of 144.4 MB` of a download the user started, `144.4 MB · automatic update` of a background one.
    private static func downloadDetail(_ offer: UpdateOffer, _ progress: UpdateProgress?) -> String {
        if let progress { return progress.text }
        let size = offer.size.map(UpdateProgress.megabytes)
        return [size, "automatic update"].compactMap(\.self).joined(separator: " · ")
    }
}

/// The corner's activity of a download, by the version and whether the user started it: another begins anew.
private struct DownloadActivity {
    var version: String
    var manual: Bool
    var handle: ActivityHandle
}

@MainActor
protocol AppUpdatesApp: NoticePostingApp {
    var settings: Settings { get }
    var settingsApp: any ProjectSettingsApp { get }
    var activities: ActivityCenter { get }
}

extension AppStore: AppUpdatesApp {}
