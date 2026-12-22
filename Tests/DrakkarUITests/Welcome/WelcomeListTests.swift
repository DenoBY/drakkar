import AppKit
import DrakkarModel
import DrakkarServices
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Welcome list")
struct WelcomeListTests {
    private struct NoProjects: AgentProjectFinder {
        func projects() async -> [AgentProject] { [] }
    }

    @Test("The project rows keep the list's inset, which keeps them off the scroller")
    func rowsOffTheScroller() throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let app = AppStore(
            services: project.store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        app.knownProjects.all = (0..<30).map {
            Project(root: project.base.appending(path: "p\($0)", directoryHint: .isDirectory))
        }
        let welcome = WelcomeStore(app: app, finder: NoProjects(), home: project.base)
        let view = WelcomeListView(welcome: welcome, app: app)
        let window = Bench.window(with: view, size: NSSize(width: 700, height: 500))
        defer { window.close() }
        view.showLatest()
        Bench.settle(window)
        let scroll = try #require(view.subviews.lazy.compactMap { $0 as? NSScrollView }.first)
        let list = try #require(scroll.documentView)
        #expect(list.subviews.count > 30)
        #expect(list.frame.width == scroll.frame.width)
        #expect(WelcomeMetrics.listInsets.right >= ScrollerMetrics.strip)
        let right = scroll.frame.width - WelcomeMetrics.listInsets.right
        #expect(list.subviews.filter { !$0.isHidden }.allSatisfy { $0.frame.maxX <= right })
    }
}
