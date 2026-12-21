import AppKit
import DrakkarCore
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// Counts the restarts the app asks of it.
private final class RestartCounter: AppUpdater {
    private(set) var onEvent: ((AppUpdaterEvent) -> Void)?
    private(set) var restarts = 0
    func start(automatic: Bool, onEvent: @escaping (AppUpdaterEvent) -> Void) { self.onEvent = onEvent }
    func setAutomatic(_ automatic: Bool) {}
    func check() {}
    func choose(_ choice: UpdateChoice) {}
    func cancel() {}
    func restart() { restarts += 1 }
    func restartRefused() {}
}

@MainActor
@Suite("Restart now of a downloaded update")
struct UpdateRestartTests {
    /// An app with a downloaded update, and a window for the question.
    private struct Fixture {
        let bench: BenchProject
        let app: AppStore
        let updater = RestartCounter()
        let updates: AppUpdates
        let window = OffscreenWindow(size: NSSize(width: 900, height: 700))

        init() throws {
            bench = try BenchProject(name: "drakkar")
            app = AppStore(
                services: bench.store.services,
                thisMac: .inProcess(),
                commandShortcut: Keymap.keys(ofNamed:in:)
            )
            updates = AppUpdates(updater: updater, currentVersion: "0.1.0", app: app)
            app.appNotices.updates = updates
            updates.start()
            updater.onEvent?(.ready(UpdateOffer(version: "0.2.0", notes: ReleaseNotes(groups: []))))
        }

        var dialog: DialogView? {
            func find(_ view: NSView) -> DialogView? {
                (view as? DialogView) ?? view.subviews.lazy.compactMap(find).first
            }
            return window.contentView.flatMap(find)
        }
    }

    @Test("While nothing works it restarts at once, without a question")
    func restartsAtOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.bench.remove() }
        UpdateRestart.confirm(store: fixture.app, updates: fixture.updates, in: fixture.window)
        #expect(await eventually { fixture.updater.restarts == 1 })
        #expect(fixture.dialog == nil)
    }

    @Test("A background task asks first, counted as Quit Drakkar? counts it; Restart goes on, Cancel does not")
    func asksWhileBusy() async throws {
        let fixture = try Fixture()
        defer { fixture.bench.remove() }
        let task = fixture.app.activities.begin(
            "Syncing docs/ to HardBox",
            on: .server("HardBox"),
            by: .automatic,
            afterQuit: .catchesUpOnLaunch
        )
        defer { task.end() }
        #expect(await eventually { !fixture.app.activities.running.isEmpty })
        UpdateRestart.confirm(store: fixture.app, updates: fixture.updates, in: fixture.window)
        #expect(await eventually { fixture.dialog != nil })
        let dialog = try #require(fixture.dialog)
        let texts = UIProbeTexts.of(dialog)
        #expect(texts.contains(UpdateRestart.title))
        #expect(texts.contains("A task is still running. Restarting stops it:"))
        #expect(texts.contains("Syncing docs/ to HardBox"))
        #expect(dialog.hintText == "↵ restart · Esc cancel")
        dialog.onCancel?()
        #expect(fixture.updater.restarts == 0)
        UpdateRestart.confirm(store: fixture.app, updates: fixture.updates, in: fixture.window)
        #expect(await eventually { fixture.dialog != nil })
        fixture.dialog?.onDefault?()
        #expect(fixture.updater.restarts == 1)
        #expect(fixture.dialog == nil)
    }
}

/// The words a view and the views in it show.
private enum UIProbeTexts {
    static func of(_ view: NSView) -> [String] {
        let own = (view as? NSTextField).map { [$0.stringValue] } ?? []
        return own + view.subviews.flatMap(of)
    }
}
