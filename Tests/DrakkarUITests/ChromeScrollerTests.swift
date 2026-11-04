import AppKit
import DrakkarCore
import SwiftUI
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The app's scroller lies over the content and shows as over a terminal")
struct ChromeScrollerTests {
    @Test("The app's scroll view stops dead at its ends, whatever the document's size")
    func stopsAtEnds() {
        let (scroll, _) = makeScroll(document: NSSize(width: 900, height: 2000), horizontal: true)
        #expect(scroll.verticalScrollElasticity == .none)
        #expect(scroll.horizontalScrollElasticity == .none)
    }

    private func makeScroll(
        document: NSSize,
        horizontal: Bool = false,
        room: ScrollerRoom = .none
    ) -> (scroll: ChromeScrollView, window: NSWindow) {
        let window = OffscreenWindow(size: NSSize(width: 300, height: 200))
        let scroll = ChromeScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = horizontal
        scroll.scrollerRoom = room
        let view = FlippedView(frame: NSRect(origin: .zero, size: document))
        scroll.documentView = view
        window.contentView?.addSubview(scroll)
        scroll.tile()
        scroll.reflectScrolledClipView(scroll.contentView)
        return (scroll, window)
    }

    @Test("A scroller takes no width from the content, in the system's every style")
    func takesNoWidth() throws {
        let (scroll, window) = makeScroll(document: NSSize(width: 300, height: 2000))
        withExtendedLifetime(window) {
            for style in [NSScroller.Style.legacy, .overlay] {
                scroll.scrollerStyle = style
                scroll.tile()
                #expect(scroll.contentSize.width == 300)
                #expect(scroll.contentView.frame.width == 300)
            }
        }
        let scroller = try #require(scroll.verticalScroller as? ChromeScroller)
        #expect(scroller.frame.width == ScrollerMetrics.strip)
        #expect(scroller.frame.maxX == 300)
        #expect(scroller.frame.height == 200)
        #expect(scroller.isScrollable)
    }

    @Test("A scroll view that reserves the strip keeps the content off it, whether or not it scrolls")
    func reservesStrip() {
        for height in [CGFloat(50), 2000] {
            let (scroll, window) = makeScroll(document: NSSize(width: 288, height: height), room: .always)
            #expect(scroll.contentSize.width == 300 - ScrollerMetrics.strip)
            #expect(scroll.contentView.frame.width == 300 - ScrollerMetrics.strip)
            #expect(scroll.contentSize.height == 200)
            withExtendedLifetime(window) {}
        }
    }

    @Test("Room while scrolling comes with an overflowing document and goes with it")
    func roomWhileScrolling() throws {
        let (scroll, window) = makeScroll(document: NSSize(width: 300, height: 50), room: .whileScrolling)
        scroll.tracksContentWidth = true
        #expect(scroll.contentSize.width == 300)
        let document = try #require(scroll.documentView)
        document.setFrameSize(NSSize(width: 300, height: 2000))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentSize.width == 300 - ScrollerMetrics.strip)
        #expect(document.frame.width == 300 - ScrollerMetrics.strip)
        document.setFrameSize(NSSize(width: 288, height: 50))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentSize.width == 300)
        #expect(document.frame.width == 300)
        withExtendedLifetime(window) {}
    }

    @Test("A horizontal scroller lies along the bottom edge; its knob stays thin and off the edge")
    func horizontal() throws {
        let (scroll, window) = makeScroll(document: NSSize(width: 900, height: 100), horizontal: true)
        let scroller = try #require(scroll.horizontalScroller as? ChromeScroller)
        #expect(scroller.frame.height == ScrollerMetrics.strip)
        #expect(scroller.frame.maxY == 200)
        #expect(scroller.frame.width == 300)
        #expect(scroller.isScrollable)
        let knob = scroller.knobFrame
        #expect(knob.height == CGFloat(DesignTokens.Size.scrollerKnob))
        #expect(knob.maxY == scroller.bounds.maxY - CGFloat(DesignTokens.Size.scrollerInset))
        #expect(knob.width > knob.height)
        withExtendedLifetime(window) {}
    }

    @Test("A view at its end stays there through a tile, though a tile gives the clip view its full size for a moment")
    func tileKeepsTheEnd() {
        let (scroll, window) = makeScroll(document: NSSize(width: 900, height: 2000), horizontal: true, room: .always)
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 900 - clip.bounds.width, y: 2000 - clip.bounds.height))
        scroll.reflectScrolledClipView(clip)
        let end = clip.bounds.origin
        scroll.tile()
        scroll.tile()
        #expect(clip.bounds.origin == end)
        withExtendedLifetime(window) {}
    }

    @Test("The bottom strip stays only while the document is wider than the view")
    func bottomStripFollowsWidth() throws {
        let (scroll, window) = makeScroll(document: NSSize(width: 288, height: 2000), horizontal: true, room: .always)
        #expect(scroll.contentSize == NSSize(width: 288, height: 200))
        let document = try #require(scroll.documentView)
        document.setFrameSize(NSSize(width: 900, height: 2000))
        #expect(scroll.contentSize == NSSize(width: 288, height: 188))
        document.setFrameSize(NSSize(width: 288, height: 2000))
        #expect(scroll.contentSize == NSSize(width: 288, height: 200))
        withExtendedLifetime(window) {}
    }

    @Test("With nothing to scroll it is hidden and clicks pass to the content below")
    func nothingToScroll() throws {
        let (scroll, window) = makeScroll(document: NSSize(width: 300, height: 100))
        let scroller = try #require(scroll.verticalScroller as? ChromeScroller)
        #expect(!scroller.isScrollable)
        #expect(!scroller.isShown)
        #expect(scroller.hitTest(NSPoint(x: scroller.frame.midX, y: 50)) == nil)
        withExtendedLifetime(window) {}
    }

    @Test("Hidden at rest; a scroll by the program stays quiet, a scroll by the wheel shows it thin")
    func scrollsByProgramAndWheel() throws {
        let (scroll, window) = makeScroll(document: NSSize(width: 300, height: 2000))
        let scroller = try #require(scroll.verticalScroller as? ChromeScroller)
        #expect(scroller.look == .hidden)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
        scroll.reflectScrolledClipView(scroll.contentView)
        // A scroll by the program stays quiet.
        #expect(scroller.look == .hidden)
        #expect(scroller.doubleValue > 0)
        let wheel = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -40, wheel2: 0, wheel3: 0)
        )
        scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        #expect(scroller.look == .thin)
        withExtendedLifetime(window) {}
    }

    @Test("The knob moved by the mouse moves the scroll view's content, through its usual action")
    func moveScrollsTheContent() throws {
        let (scroll, window) = makeScroll(document: NSSize(width: 300, height: 2000))
        let scroller = try #require(scroll.verticalScroller as? ChromeScroller)
        scroller.move(to: 1)
        #expect(scroll.contentView.bounds.minY == 1800)
        scroller.move(to: 0)
        #expect(scroll.contentView.bounds.minY == 0)
        withExtendedLifetime(window) {}
    }

    @Test("A click on the track centres the knob on it; the knob stays within the track")
    func centresOnClick() {
        let geometry = ScrollerGeometry(track: 200, proportion: 0.5, position: 0)
        #expect(geometry.position(centredOn: 100) == 0.5)
        #expect(geometry.position(centredOn: 0) == 0)
        #expect(geometry.position(centredOn: 200) == 1)
        #expect(ScrollerGeometry(track: 200, proportion: 0.5, position: 0.5).knobStart == 50)
    }

    @Test("Show scroll bars: Always keeps the thin knob at rest, with nothing to scroll still hidden")
    func alwaysKeepsTheKnob() {
        var visibility = ScrollerVisibility()
        visibility.keepsKnobAtRest = true
        #expect(visibility.look(at: .now, scrollable: true) == .thin)
        #expect(visibility.look(at: .now, scrollable: false) == .hidden)
        #expect(visibility.fadesAt == nil)
    }

    @Test("Only the setting Always keeps the knob; a change while the app runs takes effect")
    func followsTheSetting() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }
        func set(_ value: String) {
            var domain = previous
            domain["AppleShowScrollBars"] = value
            defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
            NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        }
        set("WhenScrolling")
        let (scroll, window) = makeScroll(document: NSSize(width: 300, height: 2000))
        let scroller = try #require(scroll.verticalScroller as? ChromeScroller)
        #expect(scroller.look == .hidden)
        set("Always")
        #expect(scroller.look == .thin)
        set("Automatic")
        #expect(scroller.look == .hidden)
        withExtendedLifetime(window) {}
    }
}
