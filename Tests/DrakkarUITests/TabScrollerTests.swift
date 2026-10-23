import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Tab strips that scroll")
struct TabScrollerTests {
    @Test("The offset stays between the start and the last screenful")
    func clamp() {
        #expect(StripScroll.clamp(-20, content: 500, viewport: 200) == 0)
        #expect(StripScroll.clamp(120, content: 500, viewport: 200) == 120)
        #expect(StripScroll.clamp(400, content: 500, viewport: 200) == 300)
        #expect(StripScroll.clamp(50, content: 150, viewport: 200) == 0)
    }

    @Test("Revealing a tab scrolls just enough to show it whole")
    func revealing() {
        // In view already: no move.
        #expect(StripScroll.revealing(120...180, offset: 100, viewport: 200) == 100)
        // Cut on the left: its start goes to the left edge.
        #expect(StripScroll.revealing(80...140, offset: 100, viewport: 200) == 80)
        // Cut on the right: its end goes to the right edge.
        #expect(StripScroll.revealing(250...330, offset: 100, viewport: 200) == 130)
        // Wider than the strip: its start shows.
        #expect(StripScroll.revealing(250...500, offset: 100, viewport: 200) == 250)
    }

    @Test("Tabs cut by either edge count as out of sight")
    func hidden() {
        let spans: [ClosedRange<CGFloat>] = [0...100, 100...180, 180...260, 260...400]
        #expect(StripScroll.hidden(spans, offset: 90, viewport: 200) == [0, 3])
        #expect(StripScroll.hidden(spans, offset: 100, viewport: 160) == [0, 3])
        #expect(StripScroll.hidden(spans, offset: 0, viewport: 400).isEmpty)
    }

    @Test("The wheel moves the strip along its bigger axis; a wheel line is several points")
    func wheel() {
        // A trackpad swipe to the left gives a negative x and shows what is on the right.
        #expect(StripScroll.wheelShift(deltaX: -12, deltaY: 2, precise: true) == 12)
        // The vertical wheel: down shows what is on the right.
        #expect(StripScroll.wheelShift(deltaX: 0, deltaY: -1, precise: false) == TabOverflowMetrics.wheelLine)
        #expect(StripScroll.wheelShift(deltaX: 0, deltaY: 3, precise: false) == -3 * TabOverflowMetrics.wheelLine)
        #expect(StripScroll.wheelShift(deltaX: 0, deltaY: 0, precise: true) == 0)
    }

    @Test("The ▾ dot is the most important status out of sight: error, needs you, working, done")
    func hiddenStatus() {
        #expect(StripScroll.hiddenStatus([.idle, .working, .done]) == .working)
        #expect(StripScroll.hiddenStatus([.working, .needsYou]) == .needsYou)
        #expect(StripScroll.hiddenStatus([.needsYou, .exited(code: 1)]) == .exited(code: 1))
        #expect(StripScroll.hiddenStatus([.idle, .stopped]) == nil)
        #expect(StripScroll.hiddenStatus([]) == nil)
    }

    @Test("The ▾ tooltip counts what is out of sight and the tabs of its dot")
    func hint() {
        #expect(
            StripScroll.hint(noun: "tabs", hidden: 5, statuses: [.idle, .working, .idle, .done, .idle])
                == "All tabs: 5 out of sight, 1 working"
        )
        #expect(
            StripScroll.hint(noun: "projects", hidden: 3, statuses: [.needsYou, .working, .needsYou])
                == "All projects: 3 out of sight, 2 needs you"
        )
        #expect(StripScroll.hint(noun: "tabs", hidden: 2, statuses: [.idle, .idle]) == "All tabs: 2 out of sight")
        #expect(
            StripScroll.hint(noun: "tabs", hidden: 3, statuses: [.waitingForAgents(2), .done, .waitingForAgents(1)])
                == "All tabs: 3 out of sight, 2 waiting"
        )
    }

    @Test("Red states share one word: a single one keeps its own, several read as errors")
    func hintFailures() {
        #expect(
            StripScroll.hint(noun: "tabs", hidden: 3, statuses: [.error, .exited(code: 1), .working])
                == "All tabs: 3 out of sight, 2 errors"
        )
        #expect(
            StripScroll.hint(noun: "tabs", hidden: 2, statuses: [.exited(code: 1), .working])
                == "All tabs: 2 out of sight, 1 exited"
        )
    }

    /// Ten tabs 100 wide; the strip is 300 before a plain ▾ and 291 before one with a dot.
    private let spans: [ClosedRange<CGFloat>] = (0..<10).map { CGFloat($0 * 100)...CGFloat($0 * 100 + 100) }
    private let viewports: (plain: CGFloat, withDot: CGFloat) = (300, 291)

    private func fit(_ statuses: [AgentStatus], offset: CGFloat, revealing active: Int? = nil) -> StripScroll.Fit {
        StripScroll.Row(spans: spans, content: 1000, statuses: statuses)
            .fit(offset: offset, revealing: active, viewports: viewports)
    }

    @Test("Without a status out of sight the ▾ has no dot and the strip takes its whole room")
    func fitWithoutDot() {
        let fit = fit(Array(repeating: .idle, count: 10), offset: 900)
        #expect(fit.viewport == 300)
        #expect(fit.offset == 700)
        #expect(fit.status == nil)
        #expect(fit.hidden == Array(0...6))
    }

    @Test("A status out of sight narrows the strip for the dot")
    func fitWithDot() {
        let statuses: [AgentStatus] = Array(repeating: .idle, count: 9) + [.working]
        let fit = fit(statuses, offset: 0)
        #expect(fit.viewport == 291)
        #expect(fit.status == .working)
    }

    @Test("Scrolled to the end beside a ▾ with a dot, the strip stays at the end on the next layout")
    func fitKeepsEnd() {
        let statuses: [AgentStatus] = [.working] + Array(repeating: .idle, count: 9)
        let scroller = TabScroller()
        scroller.place(NSRect(x: 0, y: 0, width: 291, height: 36), content: 1000, offset: 0)
        scroller.scroll(by: 1000)
        #expect(scroller.offset == 709)
        for _ in 0..<2 {
            let fit = fit(statuses, offset: scroller.offset)
            scroller.place(NSRect(x: 0, y: 0, width: fit.viewport, height: 36), content: 1000, offset: fit.offset)
            #expect(scroller.offset == 709)
            #expect(!fit.hidden.contains(9))
        }
    }

    @Test("A revealed last tab stays whole on the layouts after the reveal")
    func fitRevealSurvives() {
        let statuses: [AgentStatus] = [.needsYou] + Array(repeating: .idle, count: 9)
        let revealed = fit(statuses, offset: 0, revealing: 9)
        #expect(revealed.viewport == 291)
        #expect(revealed.offset == 709)
        let next = fit(statuses, offset: revealed.offset)
        #expect(next.offset == 709)
        #expect(!next.hidden.contains(9))
    }

    @Test("The active tab scrolls into view when another becomes active, it grows or moves, or the room changes")
    func revealTrigger() {
        var trigger = RevealTrigger<Int>()
        #expect(trigger.isDue(id: 1, span: 100...200, room: 300))
        trigger.done(id: 1, span: 100...200, room: 300)
        #expect(!trigger.isDue(id: 1, span: 100...200, room: 300))
        #expect(trigger.isDue(id: 2, span: 100...200, room: 300))
        #expect(trigger.isDue(id: 1, span: 100...200, room: 280))
        // "2 panes" after its name, or a tab before it grew.
        #expect(trigger.isDue(id: 1, span: 100...250, room: 300))
        #expect(trigger.isDue(id: 1, span: 140...240, room: 300))
    }

    @Test("Picking the active tab again from the ▾ scrolls it into view")
    func revealTriggerReset() {
        var trigger = RevealTrigger<Int>()
        trigger.done(id: 1, span: 100...200, room: 300)
        trigger.reset()
        #expect(trigger.isDue(id: 1, span: 100...200, room: 300))
    }

    @Test("The scroller shifts its bounds, clamps, and reveals")
    func scroller() {
        let scroller = TabScroller()
        scroller.frame = NSRect(x: 0, y: 0, width: 100, height: 36)
        scroller.contentWidth = 300
        #expect(scroller.overflows)
        var scrolls = 0
        scroller.onScroll = { scrolls += 1 }
        #expect(scroller.scroll(by: 50))
        #expect(scroller.offset == 50)
        #expect(scroller.bounds.origin.x == 50)
        #expect(scroller.scroll(by: 500))
        #expect(scroller.offset == 200)
        #expect(!scroller.scroll(by: 10))
        #expect(scrolls == 2)
        // A narrower frame on the way does not pull back the offset asked for.
        scroller.place(NSRect(x: 0, y: 0, width: 90, height: 36), content: 300, offset: 210)
        #expect(scroller.offset == 210)
        scroller.place(NSRect(x: 0, y: 0, width: 100, height: 36), content: 300, offset: 20)
        #expect(scroller.offset == 20)
        // Fewer tabs: the offset comes back to show the end.
        scroller.scroll(by: 180)
        scroller.contentWidth = 150
        #expect(scroller.offset == 50)
        scroller.contentWidth = 80
        #expect(scroller.offset == 0)
        #expect(!scroller.overflows)
    }
}

@MainActor
@Suite("A list of tabs with the current one")
struct CurrentRowMenuTests {
    private let window: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }()

    private func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: code
            )
        )
    }

    /// The rows of the strip's ▾, as it builds them.
    private func rows(_ picked: @escaping (String) -> Void) -> [MenuItem] {
        ["main", "fix-reattach", "tests"].map { name in
            TabStripView.allTabsRow(name, isCurrent: name == "fix-reattach") { picked(name) }
        }
    }

    private func menu(_ picked: @escaping (String) -> Void) -> PopupMenu {
        var entries: [MenuEntry] = [.header("TABS", trailing: "drakkar")]
        for var item in rows(picked) {
            let name = item.title
            item.titleDot = name == "main" ? .working : nil
            item.detail = name == "fix-reattach" ? "3 panes" : nil
            entries.append(.item(item))
        }
        let menu = PopupMenu(entries, width: Metrics.allTabsMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(NSPoint(x: 100, y: 100)))
        return menu
    }

    @Test("↵ right away goes to the current tab; ↓ moves on from it")
    func highlightStartsOnCurrent() throws {
        var picked: [String] = []
        menu { picked.append($0) }.keyDown(with: try key(36, "\r"))
        let second = menu { picked.append($0) }
        second.keyDown(with: try key(125, ""))
        second.keyDown(with: try key(36, "\r"))
        #expect(picked == ["fix-reattach", "tests"])
    }

    @Test("The rows show no digit, and a digit picks none of them")
    func noDigits() throws {
        #expect(rows { _ in }.allSatisfy { $0.key == nil && $0.accessKey == nil })
        var picked: [String] = []
        let menu = menu { picked.append($0) }
        menu.keyDown(with: try key(18, "1"))
        menu.keyDown(with: try key(20, "3"))
        #expect(picked.isEmpty)
    }
}
