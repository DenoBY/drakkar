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
    }

    @Test("The active tab scrolls into view when another becomes active or the room changes")
    func revealTrigger() {
        var trigger = RevealTrigger<Int>()
        #expect(trigger.isDue(id: 1, room: 300))
        trigger.done(id: 1, room: 300)
        #expect(!trigger.isDue(id: 1, room: 300))
        #expect(trigger.isDue(id: 2, room: 300))
        #expect(trigger.isDue(id: 1, room: 280))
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
        scroller.reveal(NSRect(x: 20, y: 0, width: 40, height: 36))
        #expect(scroller.offset == 20)
        #expect(scroller.hidden([0...20, 20...60, 60...120, 120...300]) == [0, 3])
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

    private func menu(_ picked: @escaping (String) -> Void) -> PopupMenu {
        var entries: [MenuEntry] = [.header("TABS", trailing: "drakkar")]
        for (index, name) in ["main", "fix-reattach", "tests"].enumerated() {
            var item = MenuItem(name, key: "\(index + 1)") { picked(name) }
            item.accessKey = Character("\(index + 1)")
            item.isCurrent = name == "fix-reattach"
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

    @Test("A digit picks the tab at that place")
    func digitPicks() throws {
        var picked: [String] = []
        menu { picked.append($0) }.keyDown(with: try key(20, "3"))
        #expect(picked == ["tests"])
    }
}
