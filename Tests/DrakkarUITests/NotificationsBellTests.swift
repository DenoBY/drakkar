import AppKit
import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// A window of one project without git, its title bar `width` wide.
@MainActor
private struct BellFixture {
    static let width: CGFloat = 900

    let bench: BenchProject
    let app: AppStore
    let model: WindowModel
    let titleBar: TitleBarView
    let window: NSWindow

    var center: NoticeCenter { app.noticeCenter }

    init() throws {
        bench = try BenchProject(name: "drakkar")
        app = AppStore(services: bench.store.services)
        bench.store.app = app
        model = WindowModel()
        model.projects = [bench.store]
        app.windows = [model]
        titleBar = TitleBarView(window: model, store: app, hooks: WindowHooks())
        let size = NSSize(width: Self.width, height: 600)
        let content = FlippedView(frame: NSRect(origin: .zero, size: size))
        window = Bench.window(with: content, size: size)
        titleBar.frame = NSRect(x: 0, y: 0, width: Self.width, height: DesignTokens.Size.titlebar + 1)
        content.addSubview(titleBar)
    }

    func remove() {
        window.close()
        bench.remove()
    }

    var bell: ChromeButton? {
        titleBar.subviews.first { $0.accessibilityIdentifier() == TitleBarView.bellIdentifier } as? ChromeButton
    }

    var branch: NSView? {
        titleBar.subviews.first { $0.accessibilityIdentifier() == TitleBarView.branchIdentifier }
    }

    /// Lets the bell render what the center holds now and lays the bar out.
    func settle() async {
        await Bench.drain()
        titleBar.layoutSubtreeIfNeeded()
    }

    /// Posts a notice of a terminal tab of the project straight into the history, where it counts as missed;
    /// each from a tab of its own, so they do not join.
    @discardableResult
    func postMissed(_ title: String) -> UUID {
        var source = bench.store.noticeSource
        source.tab = UUID()
        return center.post(.terminal(title: title, body: "npm run build"), category: .terminal, from: source, in: nil)
    }
}

@MainActor
@Suite("The bell of the notifications in the title bar")
struct NotificationsBellTests {
    @Test("Without a branch the bell keeps its place: a 28-point square 8 from the right edge, the tabs 12 before it")
    func layoutWithoutBranch() async throws {
        let fixture = try BellFixture()
        defer { fixture.remove() }
        await fixture.settle()
        let bell = try #require(fixture.bell)
        #expect(fixture.branch?.isHidden == true)
        #expect(bell.frame.width == Scale.length(28))
        #expect(bell.frame.height == Scale.length(28))
        #expect(abs(bell.frame.maxX - (BellFixture.width - DesignTokens.Space.s8)) <= 0.5)
        #expect(abs(bell.frame.midY - DesignTokens.Size.titlebar / 2) <= 0.5)
        let open = try #require(fixture.titleBar.subviews.first { ($0 as? ChromeButton)?.icon == .plus })
        #expect(open.frame.maxX <= bell.frame.minX - DesignTokens.Space.s12)
        #expect(bell.title.isEmpty)
        #expect(bell.toolTip == "Notifications")
    }

    @Test("Missed notices show their count in the body colour; the bell grows leftwards, its right edge stays")
    func missedCount() async throws {
        let fixture = try BellFixture()
        defer { fixture.remove() }
        fixture.postMissed("Build finished")
        fixture.postMissed("Tests failed")
        await fixture.settle()
        let bell = try #require(fixture.bell)
        #expect(fixture.center.missedCount == 2)
        #expect(bell.title == "2")
        #expect(bell.textColor == Theme.Color.textBody)
        #expect(bell.frame.width > Scale.length(28))
        #expect(abs(bell.frame.maxX - (BellFixture.width - DesignTokens.Space.s8)) <= 0.5)

        fixture.center.openHistory()
        await fixture.settle()
        #expect(bell.title.isEmpty)
        #expect(bell.textColor == nil)
        #expect(bell.hoverTextColor == Theme.Color.textPrimary)
        #expect(bell.frame.width == Scale.length(28))
    }

    @Test("An unsolved problem turns the bell and its count red and names itself in the tooltip until it is solved")
    func problemIsRed() async throws {
        let fixture = try BellFixture()
        defer { fixture.remove() }
        fixture.postMissed("Build finished")
        fixture.app.isHookServerDown = true
        await fixture.settle()
        let bell = try #require(fixture.bell)
        #expect(bell.title == "1")
        #expect(bell.textColor == Theme.Color.statusError)
        let tip = try #require(bell.toolTip)
        #expect(tip.hasPrefix("Notifications · "))
        #expect(tip.contains("lost touch"))

        fixture.center.openHistory()
        await fixture.settle()
        #expect(bell.title.isEmpty)
        #expect(bell.textColor == Theme.Color.statusError)

        fixture.app.isHookServerDown = false
        await fixture.settle()
        #expect(bell.textColor == nil)
        #expect(bell.toolTip == "Notifications")
    }

    @Test("The history opens under the bell, pinned problem first, then groups by project, and closes on Esc")
    func historyPopover() async throws {
        let fixture = try BellFixture()
        defer { fixture.remove() }
        fixture.postMissed("Build finished")
        fixture.center.post(.welcome("Welcome back"), category: .app, in: nil)
        fixture.app.isHookServerDown = true
        await fixture.settle()
        let bell = try #require(fixture.bell)
        fixture.titleBar.showNotifications()
        await fixture.settle()
        let host = try #require(OverlayHost.of(fixture.window))
        let menu = try #require(host.subviews.compactMap { $0 as? NoticeHistoryMenu }.first)
        #expect(fixture.center.isHistoryOpen)
        #expect(fixture.center.missedCount == 0)
        #expect(bell.isOn)
        let bellInHost = host.convert(bell.bounds, from: bell)
        #expect(abs(menu.frame.maxX - bellInHost.maxX) <= 0.5)
        #expect(menu.frame.minY >= bellInHost.maxY)
        #expect(menu.frame.width == Metrics.noticeWidth)

        let shown = Self.texts(in: menu)
        let pinned = try #require(shown.firstIndex { $0.contains("lost touch") })
        let app = try #require(shown.firstIndex(of: "APP"))
        let project = try #require(shown.firstIndex(of: "DRAKKAR"))
        #expect(pinned < min(app, project))
        // The welcome came last: its group is first.
        #expect(app < project)

        menu.cancelOperation(nil)
        await fixture.settle()
        #expect(!fixture.center.isHistoryOpen)
        #expect(!bell.isOn)
        #expect(menu.superview == nil)
    }

    @Test("An empty history says so and what comes into it")
    func emptyHistory() async throws {
        let fixture = try BellFixture()
        defer { fixture.remove() }
        await fixture.settle()
        fixture.titleBar.showNotifications()
        await fixture.settle()
        let host = try #require(OverlayHost.of(fixture.window))
        let menu = try #require(host.subviews.compactMap { $0 as? NoticeHistoryMenu }.first)
        let shown = Self.texts(in: menu)
        #expect(shown.contains("No notifications yet"))
        #expect(shown.contains("What Drakkar tells you stays here until you quit."))
        menu.close()
    }

    /// The words of every label under `view`, top to bottom in its document.
    private static func texts(in view: NSView) -> [String] {
        var labels: [(y: CGFloat, text: String)] = []
        func walk(_ view: NSView) {
            if let label = view as? NSTextField, !label.stringValue.isEmpty, let superview = label.superview {
                let frame = superview.convert(label.frame, to: nil)
                labels.append((-frame.maxY, label.stringValue))
            }
            view.subviews.forEach(walk)
        }
        walk(view)
        return labels.sorted { $0.y < $1.y }.map(\.text)
    }
}
