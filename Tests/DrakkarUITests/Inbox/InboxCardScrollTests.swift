import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The Inbox card's page")
struct InboxCardScrollTests {
    private final class RecordingScrollView: NSScrollView {
        var wheels = 0

        override func scrollWheel(with event: NSEvent) {
            wheels += 1
        }
    }

    private static func wheelEvent() throws -> NSEvent {
        let wheel = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -120, wheel2: 0, wheel3: 0)
        )
        return try #require(NSEvent(cgEvent: wheel))
    }

    private static func page(in scroll: NSScrollView) -> MarkdownPreviewView {
        let page = MarkdownPreviewView(directory: "", flush: Theme.Color.surfaceTerminal) { _ in nil }
        let document = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 2000))
        page.frame = document.bounds
        document.addSubview(page)
        scroll.documentView = document
        return page
    }

    @Test("The wheel over the page goes to the scroll view of the card around it")
    func wheelGoesUp() throws {
        let scroll = RecordingScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let page = Self.page(in: scroll)
        page.passScrollUp()
        page.scrollWheel(with: try Self.wheelEvent())
        #expect(scroll.wheels == 1)
    }

    @Test("Only a page that scrolls itself has a scroller under the pointer", arguments: [true, false])
    func scrollerUnderPointer(passesScrollUp: Bool) throws {
        let page = Self.page(in: NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200)))
        if passesScrollUp { page.passScrollUp() }
        page.layoutSubtreeIfNeeded()
        let scroller = try #require(page.subviews.compactMap { $0 as? ChromeScroller }.first)
        scroller.knobProportion = 0.9
        let overStrip = NSPoint(x: page.frame.maxX - ScrollerMetrics.strip / 2, y: 100)
        #expect((page.hitTest(overStrip) === scroller) == !passesScrollUp)
    }

    @Test("A page that scrolls itself keeps the wheel")
    func wheelStays() throws {
        let scroll = RecordingScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let page = Self.page(in: scroll)
        page.scrollWheel(with: try Self.wheelEvent())
        #expect(scroll.wheels == 0)
    }
}
