import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// Backlog storage whose read waits until the test lets it go.
private final class HeldBacklogStorage: BacklogStorage {
    let read = Latch()

    func load(project: String) async -> Backlog? {
        await read.wait()
        return Backlog()
    }

    func keep(_ backlog: Backlog, project: String, previous: Backlog) {}

    func flush() async {}
}

/// Add to Backlog over a project window.
@MainActor
@Suite("Add to Backlog", .hangGuard)
struct BacklogAddDialogTests {
    private static func dialog(in window: NSWindow) -> DialogView? {
        func find(_ view: NSView) -> DialogView? {
            (view as? DialogView) ?? view.subviews.lazy.compactMap(find).first
        }
        return window.contentView.flatMap(find)
    }

    private static func subtree(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree)
    }

    @Test("Add pressed while the backlog is read adds the task once the read ends, once however often pressed")
    func addWaitsForTheRead() async throws {
        let folder = try BenchProject(name: "adding")
        defer { folder.remove() }
        let storage = HeldBacklogStorage()
        var services = folder.store.services
        services.backlog = storage
        let app = AppStore(services: services, thisMac: .inProcess(), commandShortcut: Keymap.keys(ofNamed:in:))
        let project = folder.store
        project.app = app
        let window = OffscreenWindow(size: NSSize(width: 1000, height: 700))
        window.contentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        BacklogAddDialog.show(
            for: project,
            in: window,
            screen: nil,
            draft: BacklogDraft(title: "Fix the bell", body: "It rings twice.", label: .bug)
        )
        let backlog = try #require(project.rootBacklog)
        let dialog = try #require(Self.dialog(in: window))
        let add = try #require(
            Self.subtree(dialog).compactMap { $0 as? ChromeButton }.first { $0.title == "Add" }
        )
        #expect(!backlog.isLoaded)

        dialog.onDefault?()
        dialog.onDefault?()

        #expect(!add.isEnabled)
        #expect(Self.dialog(in: window) === dialog)
        storage.read.open()
        #expect(await eventually { Self.dialog(in: window) == nil })
        #expect(backlog.tasks.map(\.title) == ["Fix the bell"])
        #expect(backlog.tasks.first?.body == "It rings twice.")
        #expect(backlog.tasks.first?.label == .bug)
    }
}
