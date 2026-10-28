import AppKit
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("A project's notice in a window of several projects")
struct ProjectNoticeTests {
    /// The projects `drakkar` and `primrose`, each on its own folder, in one window of a fresh app store.
    private struct Fixture {
        let benches: [BenchProject]
        let app: AppStore
        let window: WindowModel

        var drakkar: ProjectStore { benches[0].store }
        var primrose: ProjectStore { benches[1].store }

        func remove() { benches.forEach { $0.remove() } }
    }

    private func fixture() throws -> Fixture {
        let benches = [try BenchProject(name: "drakkar"), try BenchProject(name: "primrose")]
        let app = AppStore(services: benches[0].store.services)
        let window = WindowModel()
        window.projects = benches.map(\.store)
        app.windows = [window]
        return Fixture(benches: benches, app: app, window: window)
    }

    @Test("The title leads with the project's name only while the window holds other projects too")
    func titleNamesProject() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let title = "workspace-wait-fixes merged into main · removed"
        #expect(
            ProjectWindowController.noticeTitle(title, of: fixture.drakkar, in: fixture.window)
                == "drakkar · workspace-wait-fixes merged into main · removed"
        )
        fixture.window.projects = [fixture.drakkar]
        #expect(ProjectWindowController.noticeTitle(title, of: fixture.drakkar, in: fixture.window) == title)
    }

    @Test("A click on the notice's text shows its project again; on its own project it changes nothing")
    func clickSelectsProject() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.window.selectedProjectID = fixture.primrose.id
        let notice = NoticeView(dot: .done, title: "drakkar · ws merged into main · removed", detail: nil, links: [])
        ProjectWindowController.showsProjectOnClick(notice, project: fixture.drakkar, store: fixture.app)
        let width = Metrics.noticeWidth
        notice.frame = NSRect(x: 0, y: 0, width: width, height: notice.fittingHeight(width: width))
        notice.layout()
        let title = try #require(notice.subviews.compactMap { $0 as? TextLabel }.first)
        let point = NSPoint(x: title.frame.midX, y: title.frame.midY)
        #expect(notice.hitTest(point) === notice)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        notice.mouseDown(with: event)
        #expect(fixture.window.selectedProject === fixture.drakkar)
        fixture.app.windowToFocus = nil
        notice.mouseDown(with: event)
        #expect(fixture.window.selectedProject === fixture.drakkar)
        #expect(fixture.app.windowToFocus == nil)
    }
}
