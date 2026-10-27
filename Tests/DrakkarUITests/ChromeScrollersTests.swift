import AppKit
import SwiftUI
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A SwiftUI scroll view draws the app's scrollers")
struct ChromeScrollersTests {
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants(of:))
    }

    @Test("chromeScrollers() swaps the system scrollers for ChromeScroller, also after an update")
    func swapsScrollers() throws {
        let tall = ScrollView {
            Color.clear.frame(height: 2000).chromeScrollers()
        }
        let hosting = NSHostingView(rootView: tall.frame(width: 300, height: 200))
        hosting.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        let scroll = try #require(descendants(of: hosting).compactMap { $0 as? NSScrollView }.first)
        #expect(scroll.verticalScroller is ChromeScroller)
        #expect(scroll.horizontalScroller is ChromeScroller)

        hosting.rootView = tall.frame(width: 300, height: 150)
        hosting.layoutSubtreeIfNeeded()
        #expect(scroll.verticalScroller is ChromeScroller)
    }
}
