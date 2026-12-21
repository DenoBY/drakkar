import DrakkarCore
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// An updater that records what the store asks of it; the test plays its events.
final class FakeUpdater: AppUpdater {
    private(set) var onEvent: ((AppUpdaterEvent) -> Void)?
    /// The switch passed at start, `nil` before it.
    private(set) var started: Bool?
    /// Each switch change passed after the start.
    private(set) var automatic: [Bool] = []
    private(set) var checks = 0
    private(set) var choices: [UpdateChoice] = []
    private(set) var cancels = 0
    private(set) var restarts = 0
    private(set) var refusals = 0

    func start(automatic: Bool, onEvent: @escaping (AppUpdaterEvent) -> Void) {
        self.onEvent = onEvent
        started = automatic
    }
    func setAutomatic(_ automatic: Bool) { self.automatic.append(automatic) }
    func check() { checks += 1 }
    func choose(_ choice: UpdateChoice) { choices.append(choice) }
    func cancel() { cancels += 1 }
    func restart() { restarts += 1 }
    func restartRefused() { refusals += 1 }

    func tell(_ events: AppUpdaterEvent...) { events.forEach { onEvent?($0) } }
}

@MainActor
@Suite("App updates")
struct AppUpdatesTests {
    private static let offer = UpdateOffer(
        version: "0.2.0",
        notes: ReleaseNotes(groups: [.init(heading: "Fixed", lines: ["One", "Two", "Three"])]),
        size: 141_400_000
    )

    /// Starts updates of version `version` over a fake updater.
    ///
    /// The updater holds the store weakly, as the app's composition root keeps it: a test that plays events keeps the
    /// store alive.
    private func started(_ harness: Harness, version: String = "0.1.0") -> (AppUpdates, FakeUpdater) {
        let updater = FakeUpdater()
        let updates = AppUpdates(updater: updater, currentVersion: version, app: harness.store)
        harness.store.appNotices.updates = updates
        updates.start()
        return (updates, updater)
    }

    private func updateNotices(_ harness: Harness) -> [UpdateNotice] {
        harness.store.noticeCenter.history.compactMap {
            if case .update(let update) = $0.content { update } else { nil }
        }
    }

    @Test("Check for Updates… opens the window on a check, which finds the update, downloads it and gets it ready")
    func manualPath() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updates.checkForUpdates()
        #expect(updates.isWindowShown)
        #expect(updates.phase == .checking)
        #expect(updater.checks == 1)
        updater.tell(.checking, .found(Self.offer, downloaded: false, userAsked: true))
        #expect(updates.phase == .available(Self.offer))
        updates.install()
        #expect(updater.choices == [.install])
        updater.tell(.downloadStarted(expected: nil), .downloadSize(141_400_000), .downloaded(bytes: 76_200_000))
        #expect(updates.phase == .downloading(Self.offer, UpdateProgress(received: 76_200_000, expected: 141_400_000)))
        updater.tell(.downloaded(bytes: 65_200_000), .ready(Self.offer))
        #expect(updates.phase == .ready(Self.offer))
        updates.restart()
        #expect(updates.isRestarting)
        #expect(updater.restarts == 1)
        // The window shows each step: no notice repeats it.
        #expect(updateNotices(harness).isEmpty)
    }

    @Test("The download's line: 76.2 MB of 141.4 MB, the received bytes alone while the size is unknown")
    func progressText() {
        #expect(UpdateProgress(received: 76_200_000, expected: 141_400_000).text == "76.2 MB of 141.4 MB")
        #expect(UpdateProgress(received: 76_200_000, expected: nil).text == "76.2 MB")
        #expect(UpdateProgress(received: 70_700_000, expected: 141_400_000).fraction == 0.5)
    }

    @Test("A background download that finished is told once, with the first change and how many more")
    func backgroundReady() throws {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.downloadingInBackground(Self.offer))
        #expect(updates.phase == .downloading(Self.offer, nil))
        #expect(updateNotices(harness).isEmpty)
        updater.tell(.ready(Self.offer), .ready(Self.offer))
        let notice = try #require(updateNotices(harness).first)
        #expect(updateNotices(harness).count == 1)
        #expect(notice.title == "Drakkar 0.2.0 is ready")
        #expect(notice.detail == "One")
        #expect(notice.moreChanges == 2)
        // A downloaded update installs on quit anyway: leaving it is not missed.
        #expect(harness.store.noticeCenter.history.first?.countsAsMissed == false)
    }

    @Test("Check for Updates… with a downloaded update opens Ready at once, and with a download running, Downloading")
    func menuOnUpdateInHand() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.downloadingInBackground(Self.offer))
        updates.checkForUpdates()
        #expect(updates.phase == .downloading(Self.offer, nil))
        updates.hideWindow()
        updater.tell(.ready(Self.offer))
        updates.checkForUpdates()
        #expect(updates.isWindowShown)
        #expect(updates.phase == .ready(Self.offer))
        #expect(updater.checks == 0)
    }

    @Test(
        "Later leaves a downloaded update to install on quit; Restart goes on to the updater, a refused quit undoes it"
    )
    func restartFromNotice() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.ready(Self.offer))
        updates.later()
        #expect(updater.choices == [.later])
        #expect(updates.phase == .ready(Self.offer))
        updates.restart()
        #expect(updater.restarts == 1)
        #expect(updates.isRestarting)
        updates.restartRefused()
        updates.restartRefused()
        #expect(!updates.isRestarting)
        #expect(updater.refusals == 1)
        updates.restart()
        updater.tell(.failed(UpdateFailure(.download, reason: "its signature did not match.")))
        #expect(!updates.isRestarting)
    }

    @Test("A held update whose installation ended leaves Ready quietly: its notice goes, and Check asks the updater")
    func readyWithdrawn() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.ready(Self.offer))
        updates.checkForUpdates()
        updates.restart()
        updater.tell(.readyWithdrawn(Self.offer))
        #expect(updates.phase == .idle)
        #expect(!updates.isRestarting)
        #expect(!updates.isWindowShown)
        let shown = harness.store.noticeCenter.stacks.values.flatMap(\.self)
        #expect(shown.isEmpty)
        #expect(updateNotices(harness).count == 1)
        updates.checkForUpdates()
        #expect(updater.checks == 1)
        #expect(updates.phase == .checking)
    }

    @Test("An installation that stopped after Restart shows why in the window, and Retry downloads the update again")
    func installFailed() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.ready(Self.offer))
        updates.restart()
        updater.tell(.installFailed(.noPermission(folder: "/Applications")))
        #expect(updates.phase == .installFailed(Self.offer, .noPermission(folder: "/Applications")))
        #expect(!updates.isRestarting)
        #expect(updates.isWindowShown)
        let shown = harness.store.noticeCenter.stacks.values.flatMap(\.self)
        #expect(shown.isEmpty)
        updates.hideWindow()
        updates.checkForUpdates()
        #expect(updates.isWindowShown)
        #expect(updater.checks == 0)
        updates.retry()
        #expect(updater.checks == 1)
        updater.tell(.checking, .found(Self.offer, downloaded: false, userAsked: true))
        #expect(updater.choices == [.install])
        #expect(updates.phase == .downloading(Self.offer, UpdateProgress(received: 0, expected: 141_400_000)))
    }

    @Test("Why an installation stopped, and what Retry does about it")
    func installProblemWords() {
        let denied = InstallProblem.noPermission(folder: "/Applications")
        #expect(
            denied.sentence == "The installation stopped: macOS did not let Drakkar replace itself in /Applications."
        )
        #expect(denied.retry == "Retry downloads it again, then macOS asks for permission again.")
        #expect(InstallProblem.damaged.sentence == "The installation stopped: the downloaded update is damaged.")
        #expect(InstallProblem.damaged.retry == "Retry downloads it again.")
    }

    @Test("Another version's withdrawal leaves the update in hand as it is")
    func readyWithdrawnOfAnotherVersion() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.ready(Self.offer))
        updater.tell(.readyWithdrawn(UpdateOffer(version: "0.1.9", notes: Self.offer.notes)))
        #expect(updates.phase == .ready(Self.offer))
    }

    @Test("A newer version that replaces a downloaded one is told in its place, and Restart installs it")
    func replacedByNewer() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        let newer = UpdateOffer(version: "0.3.0", notes: Self.offer.notes)
        updater.tell(.ready(Self.offer))
        updates.later()
        updater.tell(.readyWithdrawn(Self.offer), .downloadingInBackground(newer))
        #expect(updates.phase == .downloading(newer, nil))
        updater.tell(.ready(newer))
        #expect(updates.phase == .ready(newer))
        #expect(updateNotices(harness).map(\.title) == ["Drakkar 0.3.0 is ready", "Drakkar 0.2.0 is ready"])
        updates.restart()
        #expect(updater.restarts == 1)
    }

    @Test("The same failure of each hourly try is told once")
    func repeatedDownloadFailure() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        defer { withExtendedLifetime(updates) {} }
        for _ in 0..<3 {
            updater.tell(
                .downloadingInBackground(Self.offer),
                .failed(UpdateFailure(.download, reason: "this Mac went offline."))
            )
        }
        #expect(updateNotices(harness).count == 1)
    }

    @Test("With automatic updates off a scheduled check's find is told with Install…, which opens the window on it")
    func availableWhenOff() throws {
        let harness = Harness()
        harness.store.appSettings.settings.checkForUpdates = false
        let (updates, updater) = started(harness)
        #expect(updater.started == false)
        updater.tell(.found(Self.offer, downloaded: false, userAsked: false))
        let notice = try #require(updateNotices(harness).first)
        #expect(notice.title == "Drakkar 0.2.0 is available")
        updates.showWindow()
        #expect(updates.isWindowShown)
        #expect(updates.phase == .available(Self.offer))
        #expect(updater.checks == 0)
        updates.skip()
        #expect(updater.choices == [.skip])
        #expect(updates.phase == .upToDate)
        #expect(!updates.isWindowShown)
    }

    @Test("A find the user answered Later is checked again when the window opens on it")
    func laterThenInstall() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updates.checkForUpdates()
        updater.tell(.found(Self.offer, downloaded: false, userAsked: true))
        updates.later()
        updater.tell(.sessionEnded)
        #expect(!updates.isWindowShown)
        updates.showWindow()
        #expect(updater.checks == 2)
        #expect(updates.phase == .checking)
    }

    @Test("Cancel stops the check and goes back to what was known; Cancel download leaves the update found")
    func cancel() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updates.checkForUpdates()
        updates.cancel()
        #expect(updates.phase == .idle)
        #expect(!updates.isWindowShown)
        #expect(updater.cancels == 1)
        updates.checkForUpdates()
        updater.tell(.found(Self.offer, downloaded: false, userAsked: true))
        updates.install()
        updater.tell(.downloadStarted(expected: 141_400_000), .downloaded(bytes: 1_000_000))
        updates.cancel()
        #expect(updater.cancels == 2)
        #expect(updates.phase == .available(Self.offer))
    }

    @Test("A check that failed shows why, and Retry checks again; up to date after it")
    func checkFailed() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updates.checkForUpdates()
        updater.tell(.failed(UpdateFailure(.check, reason: "drakkar.run did not answer: this Mac is offline.")))
        #expect(updates.phase == .checkFailed(reason: "drakkar.run did not answer: this Mac is offline."))
        updates.retry()
        #expect(updates.phase == .checking)
        #expect(updater.checks == 2)
        updater.tell(.upToDate)
        #expect(updates.phase == .upToDate)
        #expect(updateNotices(harness).isEmpty)
    }

    @Test("A download that failed says how far it got; Retry checks and downloads the same version at once")
    func downloadFailed() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updates.checkForUpdates()
        updater.tell(.found(Self.offer, downloaded: false, userAsked: true))
        updates.install()
        updater.tell(.downloadStarted(expected: 141_400_000), .downloaded(bytes: 76_200_000))
        updater.tell(.failed(UpdateFailure(.download, reason: "the connection was lost.")))
        let reason = "The download stopped at 76.2 MB of 141.4 MB: the connection was lost."
        let progress = UpdateProgress(received: 76_200_000, expected: 141_400_000)
        #expect(updates.phase == .downloadFailed(Self.offer, reason: reason, progress: progress))
        #expect(updateNotices(harness).isEmpty)
        updates.retry()
        #expect(updater.checks == 2)
        updater.tell(.checking, .found(Self.offer, downloaded: false, userAsked: true))
        #expect(updater.choices == [.install, .install])
        #expect(updates.phase == .downloading(Self.offer, UpdateProgress(received: 0, expected: 141_400_000)))
    }

    @Test("A background download that failed is told with the same words, and its Retry downloads again")
    func backgroundDownloadFailed() throws {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.downloadingInBackground(Self.offer))
        updater.tell(.failed(UpdateFailure(.download, reason: "the connection was lost.")))
        let notice = try #require(updateNotices(harness).first)
        #expect(notice.title == "Could not download Drakkar 0.2.0")
        #expect(notice.detail == "The download stopped: the connection was lost.")
        updates.retry()
        #expect(updater.checks == 1)
        #expect(!updates.isWindowShown)
        #expect(updates.phase == .downloading(Self.offer, UpdateProgress(received: 0, expected: 141_400_000)))
    }

    @Test("The user's download is their task with a share and Cancel, hidden while the window shows it, until ready")
    func manualDownloadActivity() throws {
        let harness = Harness()
        let (updates, updater) = started(harness)
        let center = harness.store.activities
        updates.checkForUpdates()
        updater.tell(.checking, .found(Self.offer, downloaded: false, userAsked: true))
        #expect(center.activities.isEmpty)
        updates.install()
        updater.tell(.downloadStarted(expected: nil), .downloadSize(141_400_000), .downloaded(bytes: 51_300_000))
        let task = try #require(center.activities.first)
        #expect(center.activities.count == 1)
        #expect(task.title == "Downloading Drakkar 0.2.0")
        #expect(task.machine == .thisMac && task.place == nil)
        #expect(task.starter == .user)
        #expect(task.detail == "51.3 MB of 141.4 MB")
        #expect(task.progress?.text == "36%")
        #expect(task.cancel?.title == "Download of Drakkar 0.2.0 cancelled")
        #expect(task.isShownElsewhere)
        updates.hideWindow()
        #expect(center.activities.first?.isShownElsewhere == false)
        center.activities.first?.reopen?()
        #expect(updates.isWindowShown)
        #expect(center.activities.first?.isShownElsewhere == true)
        updater.tell(.downloaded(bytes: 90_100_000), .ready(Self.offer))
        #expect(center.activities.isEmpty)
    }

    @Test("Cancel of the download's task stops the download as the window's Cancel download does")
    func cancelDownloadActivity() throws {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.found(Self.offer, downloaded: false, userAsked: false))
        updates.install()
        updater.tell(.downloadStarted(expected: 141_400_000))
        let task = try #require(harness.store.activities.activities.first)
        #expect(harness.store.activities.cancel(task.id) != nil)
        #expect(updater.cancels == 1)
        #expect(updates.phase == .available(Self.offer))
        #expect(harness.store.activities.activities.isEmpty)
    }

    @Test("A background download is Drakkar's task with no share or Cancel, and it ends as the download fails")
    func backgroundDownloadActivity() throws {
        let harness = Harness()
        let (updates, updater) = started(harness)
        defer { withExtendedLifetime(updates) {} }
        updater.tell(.downloadingInBackground(Self.offer))
        let task = try #require(harness.store.activities.activities.first)
        #expect(task.title == "Downloading Drakkar 0.2.0")
        #expect(task.starter == .automatic)
        #expect(task.progress == nil && task.cancel == nil)
        #expect(task.detail == "141.4 MB · automatic update")
        #expect(!task.isShownElsewhere)
        updater.tell(.failed(UpdateFailure(.download, reason: "the connection was lost.")))
        #expect(harness.store.activities.activities.isEmpty)
    }

    @Test("The download's task shows in the corner but makes quitting neither ask nor list it")
    func downloadActivityDoesNotAskBeforeQuit() async {
        let harness = Harness()
        let (updates, updater) = started(harness)
        defer { withExtendedLifetime(updates) {} }
        updater.tell(.downloadingInBackground(Self.offer))
        #expect(await eventually { harness.store.activities.shown.count == 1 })
        #expect(harness.store.activities.running.isEmpty)
        #expect(!harness.store.shouldConfirmQuit)
    }

    @Test("The window's box turns automatic updates off and on in the settings")
    func windowBox() async {
        let harness = Harness()
        let (updates, updater) = started(harness)
        defer { withExtendedLifetime(updates) {} }
        updates.setAutomatic(false)
        #expect(harness.store.settings.checkForUpdates == false)
        #expect(await eventually { updater.automatic == [false] })
    }

    @Test("A local build never starts the updater, and its checks do nothing")
    func localBuild() {
        let harness = Harness()
        let (updates, updater) = started(harness, version: "0.0.0")
        #expect(updates.isLocalBuild)
        #expect(!updates.isAvailable)
        #expect(updater.started == nil)
        updates.checkForUpdates()
        #expect(updater.checks == 0)
        #expect(!updates.isWindowShown)
    }

    @Test("The switch reaches the updater as it changes")
    func switchReachesUpdater() async {
        let harness = Harness()
        let (updates, updater) = started(harness)
        defer { withExtendedLifetime(updates) {} }
        #expect(updater.started == true)
        var off = harness.store.settings
        off.checkForUpdates = false
        await harness.store.appSettings.save(off)
        #expect(await eventually { updater.automatic == [false] })
        var changed = off
        changed.dockBadge.toggle()
        await harness.store.appSettings.save(changed)
        #expect(updater.automatic == [false])
    }
}
