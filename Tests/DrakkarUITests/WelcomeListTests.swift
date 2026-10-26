import AppKit
import DrakkarCore
import DrakkarServices
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Welcome list")
struct WelcomeListTests {
    private struct NoProjects: ClaudeProjectFinder {
        func projects() async -> [ClaudeProject] { [] }
    }

    @Test("The project rows end before the scroller, not under it")
    func rowsBesideTheScroller() throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let app = AppStore(services: project.store.services)
        app.knownProjects = (0..<30).map {
            Project(root: project.base.appending(path: "p\($0)", directoryHint: .isDirectory))
        }
        let welcome = WelcomeStore(app: app, finder: NoProjects(), home: project.base)
        let view = WelcomeListView(welcome: welcome)
        let window = Bench.window(with: view, size: NSSize(width: 700, height: 500))
        defer { window.close() }
        view.showLatest()
        Bench.settle(window)
        let scroll = try #require(view.subviews.lazy.compactMap { $0 as? NSScrollView }.first)
        let list = try #require(scroll.documentView)
        #expect(list.subviews.count > 30)
        #expect(scroll.contentSize.width < scroll.frame.width)
        #expect(list.frame.width == scroll.contentSize.width)
        let right = scroll.contentSize.width - WelcomeMetrics.listInsets.right
        #expect(list.subviews.filter { !$0.isHidden }.allSatisfy { $0.frame.maxX <= right })
    }
}
