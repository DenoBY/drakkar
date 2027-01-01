import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// A window of one project, without git unless asked, its title bar `width` wide.
@MainActor
private struct BellFixture {
    static let width: CGFloat = 900

    let bench: BenchProject
    let app: AppStore
    let model: WindowModel
    let titleBar: TitleBarView
    let window: NSWindow
    let hooks: WindowHooks

    var center: NoticeCenter { app.noticeCenter }

    init(git: Bool = false) async throws {
        bench = try BenchProject(name: "drakkar", app: BenchProject.app)
        if git { try await bench.fill(commits: 1, local: 1, remote: 0, tags: 0) }
        app = try #require(bench.app)
        model = WindowModel()
        model.projects = [bench.store]
        app.appWindows.windows = [model]
        hooks = WindowHooks()
        titleBar = TitleBarView(window: model, store: app, hooks: hooks)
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
@Suite("The bell of the notifications in the title bar", .hangGuard)
struct NotificationsBellTests {
    @Test("Without a branch the bell is a 28-point square centred over the right rail, the tabs 12 before it")
    func layoutWithoutBranch() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        await fixture.settle()
        let bell = try #require(fixture.bell)
        #expect(fixture.branch?.isHidden == true)
        #expect(bell.frame.width == Scale.length(28))
        #expect(bell.frame.height == Scale.length(28))
        #expect(abs(bell.frame.midX - (BellFixture.width - DesignTokens.Size.rail / 2)) <= 0.5)
        #expect(abs(bell.frame.midY - DesignTokens.Size.titlebar / 2) <= 0.5)
        let open = try #require(fixture.titleBar.subviews.first { ($0 as? ChromeButton)?.icon == .plus })
        #expect(open.frame.maxX <= bell.frame.minX - DesignTokens.Space.s12)
        #expect(bell.title.isEmpty)
        #expect(bell.toolTip == "Notifications")
        #expect(bell.accessibilityLabel() == "Notifications")
        #expect(bell.accessibilityValue() == nil)
    }

    @Test("The branch widget ends 4 before the bell, which stays over the rail's middle")
    func layoutWithBranch() async throws {
        let fixture = try await BellFixture(git: true)
        defer { fixture.remove() }
        await fixture.settle()
        let bell = try #require(fixture.bell)
        let branch = try #require(fixture.branch)
        #expect(!branch.isHidden)
        #expect(abs(bell.frame.midX - (BellFixture.width - DesignTokens.Size.rail / 2)) <= 0.5)
        #expect(abs(branch.frame.maxX - (bell.frame.minX - DesignTokens.Space.s4)) <= 0.5)
    }

    @Test("The history's clock stops once the history leaves its window, closed or not")
    func historyClockStops() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        await fixture.settle()
        let bell = try #require(fixture.bell)
        #expect(bell.accessibilityPerformPress())
        let host = try #require(OverlayHost.of(fixture.window))
        let history = try #require(await eventuallyRead { host.subviews.compactMap { $0 as? NoticeHistoryMenu }.first })
        let ticker = try #require(history.ticker)

        history.removeFromSuperview()

        await ticker.value
    }

    @Test("Missed notices turn the bell orange with no number on it: the count is in its tooltip and spoken value")
    func missedCount() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        fixture.postMissed("Build finished")
        fixture.postMissed("Tests failed")
        await fixture.settle()
        let bell = try #require(fixture.bell)
        #expect(fixture.center.missedCount == 2)
        #expect(bell.title.isEmpty)
        #expect(bell.textColor == Theme.Color.accentText)
        #expect(bell.toolTip == "Notifications · 2 missed")
        #expect(bell.accessibilityLabel() == "Notifications")
        #expect(bell.accessibilityValue() as? String == "2 missed")
        #expect(bell.frame.width == Scale.length(28))
        #expect(abs(bell.frame.midX - (BellFixture.width - DesignTokens.Size.rail / 2)) <= 0.5)

        fixture.center.openHistory()
        await fixture.settle()
        #expect(bell.textColor == nil)
        #expect(bell.hoverTextColor == Theme.Color.textPrimary)
        #expect(bell.toolTip == "Notifications")
        #expect(bell.accessibilityValue() == nil)
    }

    @Test("An unsolved problem turns the bell red and names itself in the tooltip, after the count, until it is solved")
    func problemIsRed() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        fixture.postMissed("Build finished")
        fixture.app.hookListening.isHookServerDown = true
        await fixture.settle()
        let bell = try #require(fixture.bell)
        #expect(bell.title.isEmpty)
        #expect(bell.textColor == Theme.Color.statusError)
        #expect(bell.accessibilityValue() as? String == "1 missed")
        let tip = try #require(bell.toolTip)
        #expect(tip.hasPrefix("Notifications · 1 missed · "))
        #expect(tip.contains("lost touch"))

        fixture.center.openHistory()
        await fixture.settle()
        #expect(bell.textColor == Theme.Color.statusError)
        #expect(bell.toolTip?.hasPrefix("Notifications · ") == true)
        #expect(bell.toolTip?.contains("missed") == false)

        fixture.app.hookListening.isHookServerDown = false
        await fixture.settle()
        #expect(bell.textColor == nil)
        #expect(bell.toolTip == "Notifications")
    }

    @Test("The history opens under the bell, pinned problem first, then the newest first, and closes on Esc")
    func historyPopover() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        fixture.postMissed("Build finished")
        fixture.center.post(.welcome("Welcome back"), category: .app, in: nil)
        fixture.app.hookListening.isHookServerDown = true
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
        // Under the bell, its right edge 8 inside the window's, as every popover keeps.
        #expect(abs(menu.frame.maxX - min(bellInHost.maxX, host.bounds.width - DesignTokens.Space.s8)) <= 0.5)
        #expect(menu.frame.minX < bellInHost.minX)
        #expect(menu.frame.minY >= bellInHost.maxY)
        #expect(menu.frame.width == Metrics.noticeWidth)

        let shown = Self.texts(in: menu)
        let pinned = try #require(shown.firstIndex { $0.contains("lost touch") })
        let welcome = try #require(shown.firstIndex(of: "Welcome back"))
        let build = try #require(shown.firstIndex(of: "Build finished"))
        let problems = try #require(shown.firstIndex(of: "NEEDS ACTION"))
        let history = try #require(shown.firstIndex(of: "NOTIFICATIONS"))
        #expect(problems < pinned && pinned < history && history < welcome)
        // The welcome came last: it is first, though of no project.
        #expect(welcome < build)
        // No headers over the rows: a row names its project, as the notice did.
        #expect(!shown.contains("APP") && !shown.contains("DRAKKAR"))
        #expect(shown.contains { $0.hasPrefix("drakkar · ") })

        menu.cancelOperation(nil)
        await fixture.settle()
        #expect(!fixture.center.isHistoryOpen)
        #expect(!bell.isOn)
        #expect(menu.superview == nil)
    }

    @Test("Once the last problem is solved the history is one group again")
    func solvedProblemTakesItsGroup() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        fixture.postMissed("Build finished")
        fixture.app.hookListening.isHookServerDown = true
        await fixture.settle()
        fixture.titleBar.showNotifications()
        await fixture.settle()
        let menu = try fixture.openMenu()
        #expect(Self.texts(in: menu).contains("NEEDS ACTION"))
        fixture.app.hookListening.isHookServerDown = false
        await fixture.settle()
        let shown = Self.texts(in: menu)
        #expect(!shown.contains("NEEDS ACTION"))
        #expect(shown.filter { $0 == "NOTIFICATIONS" }.count == 1)
        menu.close()
    }

    @Test("An empty history says so and what comes into it")
    func emptyHistory() async throws {
        let fixture = try await BellFixture()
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

    @Test("The button over the history mutes Drakkar and crosses the bell out; again, the sounds are back")
    func mute() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        fixture.titleBar.showNotifications()
        await fixture.settle()
        let host = try #require(OverlayHost.of(fixture.window))
        let menu = try #require(host.subviews.compactMap { $0 as? NoticeHistoryMenu }.first)
        menu.layoutSubtreeIfNeeded()
        let button = try #require(menu.subviews.compactMap { $0 as? ChromeButton }.first)
        #expect(menu.bounds.contains(button.frame))
        let bell = try #require(fixture.bell)
        #expect(bell.icon == .bell && button.textColor == nil)
        button.onPress?()
        await fixture.settle()
        #expect(fixture.center.isMuted)
        #expect(bell.icon == .bellOff)
        #expect(bell.toolTip?.contains("sounds off") == true)
        #expect(button.textColor == Theme.Color.accentText)
        button.onPress?()
        await fixture.settle()
        #expect(bell.icon == .bell && button.textColor == nil)
        menu.close()
    }

    @Test("What happened while this Mac was away shows in the window, its click opening the history")
    func awayToast() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        fixture.app.appWindows.keyWindowID = fixture.model.id
        let summary = AwaySummary(since: "12:03", events: 1, waiting: 1, machines: ["HardBox"])
        let id = fixture.app.appNotices.tellAway(summary)
        let notice = try #require(fixture.center.stack(in: .project(fixture.model.id)).first { $0.id == id })
        let presenter = NoticePresenter(store: fixture.app, hooks: fixture.hooks, window: fixture.window)
        let face = presenter.face(of: notice)
        #expect(face.mark == .dot(.waiting))
        #expect(face.title == "While this Mac was away")
        #expect(face.text == "1 event on HardBox since 12:03 · 1 agent waits for an answer")
        #expect(face.actions.map(\.title) == ["Show"])
        let click = try #require(face.onClick)
        click()
        #expect(fixture.app.appWindows.historyToOpen == fixture.model.id)
        #expect(fixture.center.stack(in: .project(fixture.model.id)).isEmpty)
        let quiet = AwaySummary(since: "12:03", events: 1, waiting: 0, machines: ["HardBox"])
        let done = try #require(fixture.center.notice(fixture.app.appNotices.tellAway(quiet)))
        #expect(presenter.face(of: done).mark == .dot(.done))
    }

    @Test("Kept out of the window, the summary still has the bell's one row in the history")
    func awayOutOfTheWindow() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        let bell = MachineBell(
            machines: MachinesModel(thisMac: MachineSummary(name: "This Mac", address: "Mac")),
            onRowBegan: { _ in nil },
            onRowGone: { _ in }
        )
        var parts = WindowParts.none
        parts.machineBell = bell
        fixture.hooks.install(parts)
        fixture.app.appWindows.keyWindowID = fixture.model.id
        fixture.app.appSettings.settings.notifications[.needsYou].inWindow = false
        let summary = AwaySummary(since: "12:03", events: 1, waiting: 1, machines: ["HardBox"])
        bell.cameBack(summary)
        fixture.app.appNotices.tellAway(summary)
        #expect(fixture.center.stack(in: .project(fixture.model.id)).isEmpty)
        await fixture.settle()
        fixture.titleBar.showNotifications()
        await fixture.settle()
        let shown = Self.texts(in: try fixture.openMenu())
        #expect(shown.count { $0 == "While this Mac was away" } == 1)
        #expect(shown.contains("1 event on HardBox since 12:03 · 1 agent waits for an answer"))
        #expect(bell.awaySeen)
        try fixture.openMenu().close()
    }

    /// The words of every label under `view`, top to bottom in its document.
    static func texts(in view: NSView) -> [String] {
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

@MainActor
@Suite("The buttons of the title bar under an open menu")
struct TitleBarLiveButtonsTests {
    @Test("Another button takes the pointer and opens its own menu at one click; its own button closes the menu")
    func switchMenus() async throws {
        let fixture = try await BellFixture(git: true)
        defer { fixture.remove() }
        await fixture.settle()
        let bell = try #require(fixture.bell)
        let branch = try #require(fixture.branch as? ChromeButton)
        #expect(!branch.isHidden)
        let host = try #require(OverlayHost.of(fixture.window))
        func branchMenuShown() -> Bool { host.subviews.contains { $0 is PopupMenu } }
        func historyShown() -> Bool { host.subviews.contains { $0 is NoticeHistoryMenu } }

        try fixture.click(on: branch)
        #expect(await eventually { branchMenuShown() })
        #expect(branch.isOn)
        #expect(try fixture.hit(on: bell) === bell)
        let catcher = try #require(host.subviews.compactMap { $0 as? ClickCatcher }.last)
        #expect(!catcher.arrowRects.contains { $0.contains(catcher.convert(middle(of: bell), from: nil)) })
        #expect(catcher.arrowRects.contains { $0.contains(catcher.convert(NSPoint(x: 100, y: 100), from: nil)) })

        try fixture.click(on: bell)
        #expect(historyShown())
        #expect(!branchMenuShown())
        #expect(bell.isOn)
        #expect(!branch.isOn)

        #expect(try fixture.hit(on: branch) === branch)
        try fixture.click(on: branch)
        #expect(await eventually { branchMenuShown() })
        #expect(!historyShown())
        #expect(!bell.isOn)
        #expect(branch.isOn)

        #expect(try fixture.hit(on: branch) is ClickCatcher)
        try fixture.click(on: branch)
        #expect(!branchMenuShown())
        #expect(!branch.isOn)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!branchMenuShown())
    }

    @Test("A click anywhere else closes the menu; under a dialog the buttons take neither the pointer nor clicks")
    func elsewhereAndDialogs() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        await fixture.settle()
        let bell = try #require(fixture.bell)
        let host = try #require(OverlayHost.of(fixture.window))
        fixture.titleBar.showNotifications()
        let empty = NSPoint(x: 100, y: 100)
        #expect(try fixture.click(at: empty) is ClickCatcher)
        #expect(!host.subviews.contains { $0 is NoticeHistoryMenu })
        #expect(!bell.isOn)

        let dialog = Surface(background: Theme.Color.surfaceChrome)
        dialog.frame = NSRect(x: 300, y: 200, width: 300, height: 200)
        host.present(dialog, scrim: true, dismissOnOutsideClick: nil)
        #expect(try fixture.hit(on: bell) is ClickCatcher)
        let catcher = try #require(host.subviews.compactMap { $0 as? ClickCatcher }.last)
        #expect(catcher.arrowRects == [catcher.bounds])
        try fixture.click(on: bell)
        #expect(!bell.isOn)
        #expect(dialog.superview === host)
    }
}

@MainActor
@Suite("The rows of the history behind the bell")
struct NoticeHistoryRowsTests {
    @Test("A long history opens at its top, with a line between each two rows")
    func longHistoryOpensAtTheTop() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        for number in 0..<30 { fixture.postMissed("Build \(number)") }
        await fixture.settle()
        fixture.titleBar.showNotifications()
        await fixture.settle()
        let menu = try fixture.openMenu()
        let scroll = try #require(menu.subviews.compactMap { $0 as? NSScrollView }.first)
        let content = try #require(scroll.documentView)
        #expect(content.frame.height > scroll.contentSize.height)
        #expect(scroll.contentView.bounds.minY == 0)

        let lines = content.subviews.filter { $0 is Surface && !($0 is NoticeView) }
        #expect(lines.count == 29)
        let rows = content.subviews.compactMap { $0 as? NoticeView }.sorted { $0.frame.minY < $1.frame.minY }
        #expect(rows.count == 30)
        for line in lines {
            #expect(line.frame.height == 1)
            #expect(rows.contains { $0.frame.maxY == line.frame.minY })
            #expect(rows.contains { $0.frame.minY == line.frame.maxY })
        }
    }

    @Test("The same row twice in a row shows as one with ×2, its time the newest and its ring from either")
    func repeatsFold() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        let source = fixture.tabSource()
        fixture.postFinished(from: source)
        fixture.postFinished(from: source)
        fixture.postMissed("Build finished")
        fixture.postFinished(from: source)
        await fixture.settle()
        fixture.titleBar.showNotifications()
        await fixture.settle()
        let rows = try fixture.shownRows()
        // Something else came between the third and the first two: they stay apart.
        #expect(rows.map(\.face.title) == ["Claude finished", "Build finished", "Claude finished"])
        #expect(!NotificationsBellTests.texts(in: rows[0]).contains("×2"))
        #expect(NotificationsBellTests.texts(in: rows[2]).contains("×2"))
    }

    @Test("A row with Undo stays a row of its own, however alike")
    func undoDoesNotFold() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        let task = BacklogTask(number: 7, title: "Show the count", createdAt: Date())
        let deleted = NoticeContent.tasksDeleted([BacklogNotice.Item(task: task, index: 0)])
        let until = fixture.center.now + .seconds(120)
        for _ in 0..<2 {
            let source = fixture.bench.store.noticeSource
            fixture.center.post(deleted, category: nil, from: source, in: nil, actionsLastUntil: until)
        }
        await fixture.settle()
        fixture.titleBar.showNotifications()
        await fixture.settle()
        #expect(try fixture.shownRows().count == 2)
    }

    @Test("A merge and the removal of its workspace show as one row, with the removal's time and Undo")
    func mergeTakenIn() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        let batch = UUID()
        fixture.app.workspaceTrash.trash.keep([fixture.trashed(batch: batch)], batch: batch)
        fixture.postMerge("login", into: "main")
        fixture.postRemoval("login", into: "main", batch: batch)
        await fixture.settle()
        fixture.titleBar.showNotifications()
        await fixture.settle()
        let rows = try fixture.shownRows()
        #expect(rows.count == 1)
        let shown = NotificationsBellTests.texts(in: rows[0])
        #expect(shown.contains("Merged login into main"))
        #expect(shown.contains { $0.contains("2 commits, 5 files · workspace deleted") })
        #expect(rows[0].face.actions.map(\.title) == ["Undo", "View in Git log"])
    }

    @Test("A merge of another workspace or target stays its own row beside a removal")
    func otherMergeStays() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        fixture.postMerge("login", into: "develop")
        fixture.postMerge("signup", into: "main")
        fixture.postRemoval("login", into: "main", batch: UUID())
        await fixture.settle()
        fixture.titleBar.showNotifications()
        await fixture.settle()
        let titles = try fixture.shownRows().map(\.face.title)
        #expect(titles == ["login merged into main · removed", "Merged signup into main", "Merged login into develop"])
    }

    @Test("A failed removal stays its own row beside the merge")
    func notRemovedStays() async throws {
        let fixture = try await BellFixture()
        defer { fixture.remove() }
        fixture.postMerge("login", into: "main")
        let failure = ProjectNotice.failure(
            title: "login merged into main · not removed",
            detail: "Delete it from Review."
        )
        fixture.center.post(.project(failure), category: nil, from: fixture.bench.store.noticeSource, in: nil)
        await fixture.settle()
        fixture.titleBar.showNotifications()
        await fixture.settle()
        #expect(try fixture.shownRows().count == 2)
    }
}

extension BellFixture {
    /// The open history.
    func openMenu() throws -> NoticeHistoryMenu {
        let host = try #require(OverlayHost.of(window))
        return try #require(host.subviews.compactMap { $0 as? NoticeHistoryMenu }.first)
    }

    /// The rows of the open history, top to bottom.
    func shownRows() throws -> [NoticeView] {
        let scroll = try #require(try openMenu().subviews.compactMap { $0 as? NSScrollView }.first)
        let content = try #require(scroll.documentView)
        return content.subviews.compactMap { $0 as? NoticeView }.sorted { $0.frame.minY < $1.frame.minY }
    }

    /// A record of a workspace in the trash; Undo is only offered, never run.
    func trashed(batch: UUID) -> TrashedWorktree {
        TrashedWorktree(
            entry: "entry",
            originalPath: "/tmp/login",
            trashFolder: "/tmp/.trash",
            projectRoot: "/tmp",
            commonDir: "/tmp/.git",
            gitdirID: "login",
            branch: "login",
            branchTip: nil,
            deleteBranch: nil,
            deletedAt: Date(),
            batch: batch,
            sequence: 0
        )
    }

    /// A source of a tab of the project.
    func tabSource() -> NoticeSource {
        var source = bench.store.noticeSource
        source.tab = UUID()
        source.tabTitle = "files-ignored-color"
        return source
    }

    /// Posts `claude finished` of the tab of `source` into the history.
    func postFinished(from source: NoticeSource) {
        let state = AgentStateNotice(kind: .finished, agent: .claude, place: "drakkar", body: "Finished")
        center.post(.agent(state), category: .finished, from: source, in: nil)
    }

    /// Posts the notice of a merge of `name` into the history.
    func postMerge(_ name: String, into target: String) {
        let merged = ReviewNotice.merged(
            name: name,
            target: target,
            commits: 2,
            files: 5,
            workspaceDeleted: false,
            stash: nil,
            undo: nil,
            agentFiles: 0,
            deletesAfterTurnOf: nil
        )
        center.post(.review(merged), category: nil, from: bench.store.noticeSource, in: nil)
    }

    /// Posts the notice of the removal of the merged workspace `name` into the history.
    func postRemoval(_ name: String, into target: String, batch: UUID) {
        let removal = ProjectNotice.removedMerged(
            title: "\(name) merged into \(target) · removed",
            into: target,
            undo: DeleteUndo(batch: batch, name: name)
        )
        center.post(.project(removal), category: nil, from: bench.store.noticeSource, in: nil)
    }

    /// The view a click at the middle of `view` lands on.
    func hit(on view: NSView) throws -> NSView? {
        try hit(at: middle(of: view))
    }

    /// The view a click at `point` of the window lands on.
    func hit(at point: NSPoint) throws -> NSView? {
        let content = try #require(window.contentView)
        let frame = try #require(content.superview)
        return content.hitTest(frame.convert(point, from: nil))
    }

    /// Presses and releases the mouse at the middle of `view`, on the view the window finds there.
    @discardableResult
    func click(on view: NSView) throws -> NSView {
        try click(at: middle(of: view))
    }

    /// Presses and releases the mouse at `point` of the window, on the view the window finds there.
    @discardableResult
    func click(at point: NSPoint) throws -> NSView {
        let view = try #require(try hit(at: point))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type,
                    location: point,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )
            )
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
        return view
    }
}

/// The middle of `view` in its window.
@MainActor
private func middle(of view: NSView) -> NSPoint {
    view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
}
