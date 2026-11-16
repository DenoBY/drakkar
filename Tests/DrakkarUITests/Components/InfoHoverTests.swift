import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The help behind an ⓘ opens on the pointer, stays while it is on the ⓘ or the help, and a click keeps it")
struct InfoHoverTests {
    @Test("Resting on the ⓘ opens the help after a wait; leaving before it ends opens nothing")
    func restOpens() {
        var hover = InfoHover()
        #expect(hover.entered(.anchor) == .openLater)
        #expect(hover.exited(.anchor) == .cancelWait)
        #expect(hover.waited() == .none)
        #expect(!hover.isOpen)
        #expect(hover.entered(.anchor) == .openLater)
        #expect(hover.waited() == .open(kept: false))
        #expect(hover.isOpen && !hover.isKept)
    }

    @Test("The way from the ⓘ onto the help keeps it; leaving both closes it after a wait")
    func pathToHelpKeepsIt() {
        var hover = InfoHover()
        _ = hover.entered(.anchor)
        _ = hover.waited()
        #expect(hover.exited(.anchor) == .closeLater)
        #expect(hover.entered(.help) == .cancelWait)
        #expect(hover.waited() == .none)
        #expect(hover.isOpen)
        #expect(hover.exited(.help) == .closeLater)
        #expect(hover.entered(.anchor) == .cancelWait)
        #expect(hover.exited(.anchor) == .closeLater)
        #expect(hover.waited() == .close)
        #expect(!hover.isOpen)
    }

    @Test("A click keeps the help past the pointer; another click closes it")
    func clickKeeps() {
        var hover = InfoHover()
        _ = hover.entered(.anchor)
        #expect(hover.clicked() == .open(kept: true))
        #expect(hover.waited() == .none)
        #expect(hover.exited(.anchor) == .none)
        #expect(hover.isOpen && hover.isKept)
        _ = hover.entered(.anchor)
        #expect(hover.clicked() == .close)
        #expect(!hover.isOpen && !hover.isKept)
    }

    @Test("A click on help the pointer opened keeps it; so does a press in the help")
    func keepOpened() {
        var hover = InfoHover()
        _ = hover.entered(.anchor)
        _ = hover.waited()
        #expect(hover.clicked() == .keep)
        #expect(hover.exited(.anchor) == .none)
        #expect(hover.isOpen)

        var pressed = InfoHover()
        _ = pressed.entered(.anchor)
        _ = pressed.waited()
        _ = pressed.exited(.anchor)
        _ = pressed.entered(.help)
        #expect(pressed.pressed() == .keep)
        #expect(pressed.exited(.help) == .none)
        #expect(pressed.isKept)
    }

    @Test("Help closed by Esc does not open again until the pointer comes back")
    func closedStaysShut() {
        var hover = InfoHover()
        _ = hover.entered(.anchor)
        _ = hover.waited()
        hover.closed()
        #expect(hover.waited() == .none)
        #expect(hover.exited(.anchor) == .none)
        #expect(hover.entered(.anchor) == .openLater)
    }

    private let window: NSWindow = {
        let window = OffscreenWindow(size: NSSize(width: 600, height: 400))
        window.contentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        return window
    }()

    private func help() -> InfoPopover {
        InfoPopover(title: "Ports and variables", paragraphs: ["Each workspace gets `$DRAKKAR_PORT_BASE`."], width: 320)
    }

    @Test("Help shown for the pointer lets clicks around it through; kept, a click outside closes it")
    func keptCatchesClicks() throws {
        let host = try #require(OverlayHost.of(window))
        let shown = help()
        var closes = 0
        shown.show(in: window, under: NSRect(x: 20, y: 300, width: 16, height: 16), kept: false) { closes += 1 }
        #expect(host.topmost === shown)
        #expect(!host.subviews.contains { $0 is ClickCatcher })
        let outside = NSPoint(x: 500, y: 20)
        #expect(host.hitTest(outside) == nil)
        shown.keep()
        #expect(shown.isKept)
        let catcher = try #require(host.hitTest(outside) as? ClickCatcher)
        catcher.onClick?()
        #expect(closes == 1)
        #expect(host.topmost == nil)
    }

    @Test("The help's text is selectable, names without their backticks")
    func selectable() throws {
        let shown = help()
        shown.show(in: window, under: NSRect(x: 20, y: 300, width: 16, height: 16), kept: false)
        let text = try #require(shown.paragraphViews.first)
        #expect(text.isSelectable && !text.isEditable)
        text.selectAll(nil)
        #expect(text.selectedRange().length == "Each workspace gets $DRAKKAR_PORT_BASE.".count)
        #expect(shown.texts == ["Each workspace gets $DRAKKAR_PORT_BASE."])
        shown.close()
    }
}
