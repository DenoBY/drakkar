import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// An updater that records what the store asks of it; the test plays its events.
final class FakeUpdater: AppUpdater {
    var onEvent: ((AppUpdaterEvent) -> Void)?
    /// The switch passed at start, `nil` before it.
    private(set) var started: Bool?
    /// Each switch change passed after the start.
    private(set) var automatic: [Bool] = []
    private(set) var quietChecks = 0
    private(set) var windowChecks = 0
    private(set) var shown = 0

    func start(automatic: Bool) { started = automatic }
    func setAutomatic(_ automatic: Bool) { self.automatic.append(automatic) }
    func checkQuietly() { quietChecks += 1 }
    func checkShowingWindows() { windowChecks += 1 }
    func showUpdate() { shown += 1 }

    func tell(_ event: AppUpdaterEvent) { onEvent?(event) }
}

@MainActor
@Suite("App updates")
struct AppUpdatesTests {
    /// Starts updates of version `version` over a fake updater.
    ///
    /// The updater holds the store weakly, as the app's composition root keeps it: a test that plays events keeps the
    /// store alive.
    private func started(_ harness: Harness, version: String = "0.1.0") -> (AppUpdates, FakeUpdater) {
        let updater = FakeUpdater()
        let updates = AppUpdates(updater: updater, currentVersion: version, app: harness.store)
        harness.store.updates = updates
        updates.start()
        return (updates, updater)
    }

    private func updateNotices(_ harness: Harness) -> [AvailableUpdate] {
        harness.store.noticeCenter.history.compactMap {
            if case .update(let update) = $0.content { update } else { nil }
        }
    }

    @Test("The updater's news becomes the state: checking, downloading, ready, up to date, failed")
    func states() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        #expect(updates.state == .unknown)
        updater.tell(.checking)
        #expect(updates.state == .checking)
        updater.tell(.downloading(version: "0.2.0"))
        #expect(updates.state == .downloading(version: "0.2.0"))
        updater.tell(.ready(version: "0.2.0", quiet: true))
        #expect(updates.state == .ready(version: "0.2.0"))
        updater.tell(.upToDate)
        #expect(updates.state == .upToDate)
        updater.tell(.failed)
        #expect(updates.state == .failed)
    }

    @Test("A version found while the switch is off is available, with its notice")
    func availableWhenOff() {
        let harness = Harness()
        harness.store.settings.checkForUpdates = false
        let (updates, updater) = started(harness)
        #expect(updater.started == false)
        updates.check()
        #expect(updater.quietChecks == 1)
        updater.tell(.available(version: "0.2.0", quiet: true))
        #expect(updates.state == .available(version: "0.2.0"))
        // No window is open: the notice waits in the history.
        #expect(updateNotices(harness) == [AvailableUpdate(version: "0.2.0", isReady: false, installed: "0.1.0")])
    }

    @Test("A downloaded version is told once; one the updater shows in its own window is not told")
    func oneNotice() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        defer { withExtendedLifetime(updates) {} }
        updater.tell(.ready(version: "0.2.0", quiet: false))
        #expect(updateNotices(harness).isEmpty)
        updater.tell(.ready(version: "0.2.0", quiet: true))
        updater.tell(.ready(version: "0.2.0", quiet: true))
        #expect(updateNotices(harness) == [AvailableUpdate(version: "0.2.0", isReady: true, installed: "0.1.0")])
        #expect(updateNotices(harness).first?.title == "Drakkar 0.2.0 is ready")
        #expect(updateNotices(harness).first?.detail == "Installs when you quit Drakkar")
    }

    @Test("When the updater stops showing the update its notice is taken back; a skipped version is up to date")
    func sessionEnds() throws {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.ready(version: "0.2.0", quiet: true))
        let notice = try #require(harness.store.noticeCenter.history.first)
        #expect(notice.countsAsMissed)
        updater.tell(.sessionEnded)
        #expect(harness.store.noticeCenter.history.first?.countsAsMissed == false)
        #expect(updates.state == .ready(version: "0.2.0"))
        updater.tell(.available(version: "0.3.0", quiet: true))
        updater.tell(.skipped)
        #expect(updates.state == .upToDate)
    }

    @Test("After Remind Me Later the updater's next reminder of the same version is told again")
    func remindAgain() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        defer { withExtendedLifetime(updates) {} }
        let ready = AvailableUpdate(version: "0.2.0", isReady: true, installed: "0.1.0")
        updater.tell(.ready(version: "0.2.0", quiet: true))
        updater.tell(.sessionEnded)
        updater.tell(.ready(version: "0.2.0", quiet: true))
        #expect(updateNotices(harness) == [ready, ready])
    }

    @Test("A check cancelled in the updater's window goes back to the state before it")
    func cancelledCheck() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.checking)
        updater.tell(.cycleEnded)
        #expect(updates.state == .unknown)
        updater.tell(.ready(version: "0.2.0", quiet: false))
        updater.tell(.cycleEnded)
        updates.checkShowingWindows()
        updater.tell(.checking)
        updater.tell(.cycleEnded)
        #expect(updates.state == .ready(version: "0.2.0"))
    }

    @Test("A download cancelled in the updater's window leaves the version available")
    func cancelledDownload() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.checking)
        updater.tell(.available(version: "0.2.0", quiet: false))
        updater.tell(.downloading(version: "0.2.0"))
        updater.tell(.cycleEnded)
        #expect(updates.state == .available(version: "0.2.0"))
    }

    @Test("A check that ends after what it found or how it failed keeps that")
    func finishedCycleKeepsState() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updater.tell(.checking)
        updater.tell(.downloading(version: "0.2.0"))
        updater.tell(.ready(version: "0.2.0", quiet: true))
        updater.tell(.cycleEnded)
        #expect(updates.state == .ready(version: "0.2.0"))
        updater.tell(.checking)
        updater.tell(.upToDate)
        updater.tell(.cycleEnded)
        #expect(updates.state == .upToDate)
        updater.tell(.checking)
        updater.tell(.failed)
        updater.tell(.cycleEnded)
        #expect(updates.state == .failed)
    }

    @Test("Restart… and the menu reach the updater")
    func links() {
        let harness = Harness()
        let (updates, updater) = started(harness)
        updates.showUpdate()
        updates.checkShowingWindows()
        #expect(updater.shown == 1)
        #expect(updater.windowChecks == 1)
    }

    @Test("A local build never starts the updater, and its checks do nothing")
    func localBuild() {
        let harness = Harness()
        let (updates, updater) = started(harness, version: "0.0.0")
        #expect(updates.isLocalBuild)
        #expect(updater.started == nil)
        updates.check()
        updates.showUpdate()
        #expect(updater.quietChecks == 0)
        #expect(updater.shown == 0)
    }

    @Test("The switch reaches the updater as it changes")
    func switchReachesUpdater() async {
        let harness = Harness()
        let (updates, updater) = started(harness)
        defer { withExtendedLifetime(updates) {} }
        #expect(updater.started == true)
        var off = harness.store.settings
        off.checkForUpdates = false
        await harness.store.saveSettings(off)
        #expect(await eventually { updater.automatic == [false] })
        var changed = off
        changed.dockBadge.toggle()
        await harness.store.saveSettings(changed)
        #expect(updater.automatic == [false])
    }

    @Test("Automatic download turned off in the updater's window turns the switch off, and the check with it")
    func automaticFromUpdater() async {
        let harness = Harness()
        let (updates, updater) = started(harness)
        defer { withExtendedLifetime(updates) {} }
        updater.tell(.automaticChanged(false))
        #expect(harness.store.settings.checkForUpdates == false)
        // The box turned off the download alone: the switch turns off the daily check too.
        #expect(await eventually { updater.automatic == [false] })
    }
}
