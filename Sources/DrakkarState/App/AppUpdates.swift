import DrakkarModel
import Foundation
import Observation

/// The app's updater as the update store drives it: Sparkle in the app, a stand-in in tests and harnesses.
///
/// What it does comes back as ``AppUpdaterEvent``s to ``onEvent``.
package protocol AppUpdater: AnyObject {
    /// Receives what the updater does; set before ``start(automatic:)``.
    var onEvent: ((AppUpdaterEvent) -> Void)? { get set }
    /// Starts the updater: with `automatic` it checks once a day and downloads a newer version in the background.
    func start(automatic: Bool)
    /// Turns the daily check and the background download on or off.
    func setAutomatic(_ automatic: Bool)
    /// Checks without windows of its own: what it finds comes only as events.
    func checkQuietly()
    /// Checks with the updater's own windows, as the menu's Check for Updates… does.
    func checkShowingWindows()
    /// Shows the update found in the updater's own window, with its notes and Install.
    func showUpdate()
}

/// What the updater tells the update store.
package enum AppUpdaterEvent: Sendable, Hashable {
    case checking
    case upToDate
    /// The check or the download failed; the reason is in the log.
    case failed
    case downloading(version: String)
    /// A newer version is downloaded and checked: it installs when Drakkar quits.
    ///
    /// `quiet` is true when the updater leaves telling the user to Drakkar: a check without its windows.
    case ready(version: String, quiet: Bool)
    /// A newer version was found and not downloaded: the user installs it from the updater's window.
    ///
    /// `quiet` is true when the updater leaves telling the user to Drakkar: a check without its windows.
    case available(version: String, quiet: Bool)
    /// The user skipped the version found: it is not offered again.
    case skipped
    /// The updater closed the window of an update or stopped showing it.
    case sessionEnded
    /// A check, with the download it led to, is over: told after what it found or how it failed, and also when the
    /// user cancelled it.
    case cycleEnded
    /// The user changed the automatic download in the updater's own window.
    case automaticChanged(Bool)
}

/// A newer Drakkar the updater found.
package struct AvailableUpdate: Sendable, Hashable {
    package var version: String
    /// True once downloaded: it installs when Drakkar quits.
    ///
    /// False when the user installs it from the updater's window.
    package var isReady: Bool
    /// The version running now.
    package var installed: String

    package init(version: String, isReady: Bool, installed: String) {
        self.version = version
        self.isReady = isReady
        self.installed = installed
    }
}

extension AvailableUpdate {
    /// `Drakkar 0.2.0 is ready`, or `is available` when not downloaded.
    package var title: String {
        "Drakkar \(version) is \(isReady ? "ready" : "available")"
    }

    /// What happens to a downloaded update; `nil` for one the user installs from the updater's window.
    package var detail: String? {
        isReady ? "Installs when you quit Drakkar" : nil
    }
}

/// What the updater is doing, as Settings › General shows it.
package enum UpdateState: Sendable, Hashable {
    /// Not checked in this run.
    case unknown
    case checking
    case upToDate
    case downloading(version: String)
    /// Downloaded: installs when Drakkar quits.
    case ready(version: String)
    /// Found and not downloaded.
    case available(version: String)
    case failed
}

/// Updates of the app: drives the updater by Settings › General's switch, keeps what it tells, and tells the user of
/// a newer version once.
///
/// A local build (version `0.0.0`) never starts the updater: an update would replace what the user built from
/// source. Without an updater nothing is checked.
@Observable
package final class AppUpdates {
    /// Version of the running app, from the bundle.
    package let currentVersion: String
    package private(set) var state: UpdateState = .unknown

    @ObservationIgnored private let updater: (any AppUpdater)?
    @ObservationIgnored private let app: AppStore
    /// The switch as the updater last heard it; `nil` before ``start()``.
    @ObservationIgnored private var told: Bool?
    @ObservationIgnored private var stopped = false
    /// The state before the check now running, back when the check ends with nothing to tell.
    @ObservationIgnored private var beforeCheck: UpdateState = .unknown
    /// The notice of the update the updater shows now, and that update: taken back when it stops showing it, and told
    /// again when it shows it later.
    @ObservationIgnored private var notice: (id: UUID, update: AvailableUpdate)?

    private static let log = DrakkarLog(.system)
    /// `Scripts/package_app.sh` stamps this when no `VERSION` is given: a local build.
    private static let unstamped = "0.0.0"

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
        version == unstamped || version.isEmpty
    }

    /// Starts the updater with the switch of Settings › General, and passes it each change of the switch.
    package func start() {
        guard let updater, !isLocalBuild, told == nil, !stopped else { return }
        updater.onEvent = { [weak self] event in self?.take(event) }
        let automatic = app.settings.checkForUpdates
        told = automatic
        updater.start(automatic: automatic)
        followSwitch()
    }

    /// Stops passing the switch to the updater, as the app quits.
    package func stop() {
        stopped = true
    }

    /// Checks now without the updater's windows, as Check now does: the answer is in ``state``.
    package func check() {
        guard !isLocalBuild, told != nil else { return }
        updater?.checkQuietly()
    }

    /// Checks with the updater's own windows, as the menu does.
    package func checkShowingWindows() {
        guard !isLocalBuild, told != nil else { return }
        updater?.checkShowingWindows()
    }

    /// Shows the update found in the updater's window, as Restart… and Install… do.
    package func showUpdate() {
        guard !isLocalBuild, told != nil else { return }
        updater?.showUpdate()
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

    private func take(_ event: AppUpdaterEvent) {
        switch event {
        case .checking: checkStarted()
        case .upToDate: state = .upToDate
        case .failed: state = .failed
        case .downloading(let version): state = .downloading(version: version)
        case .ready(let version, let quiet): found(version, isReady: true, quiet: quiet)
        case .available(let version, let quiet): found(version, isReady: false, quiet: quiet)
        case .skipped:
            state = .upToDate
            takeBackNotice()
        case .sessionEnded: takeBackNotice()
        case .cycleEnded: cycleEnded()
        case .automaticChanged(let automatic): automaticChanged(automatic)
        }
    }

    private func checkStarted() {
        if state != .checking { beforeCheck = state }
        state = .checking
    }

    /// A check the user cancelled tells nothing else: the state it was in goes back, an unfinished download to the
    /// version found.
    private func cycleEnded() {
        switch state {
        case .checking: state = beforeCheck
        case .downloading(let version): state = .available(version: version)
        default: break
        }
    }

    /// Keeps the newer `version` found, and tells of it when the updater leaves that to Drakkar: once while its notice
    /// is up, again when the updater reminds of it after its window was closed.
    private func found(_ version: String, isReady: Bool, quiet: Bool) {
        state = isReady ? .ready(version: version) : .available(version: version)
        let update = AvailableUpdate(version: version, isReady: isReady, installed: currentVersion)
        guard quiet, notice?.update != update else { return }
        takeBackNotice()
        let id = app.noticeCenter.post(.update(update), category: .app, in: app.appNoticeWindow)
        notice = (id, update)
    }

    private func takeBackNotice() {
        guard let notice else { return }
        self.notice = nil
        app.noticeCenter.withdraw(notice.id)
    }

    /// The box in the updater's window is the same choice as the switch: it is saved in the settings, and the switch
    /// passes it back to the updater whole, the daily check with the download.
    private func automaticChanged(_ automatic: Bool) {
        guard app.settings.checkForUpdates != automatic else { return }
        Self.log.info("Automatic updates changed in the updater's window", detail: "\(automatic)")
        var updated = app.settings
        updated.checkForUpdates = automatic
        app.saveSettingsSoon(updated)
    }
}
