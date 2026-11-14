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
        let window = OffscreenWindow(size: hosting.frame.size)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        let scroll = try #require(descendants(of: hosting).compactMap { $0 as? NSScrollView }.first)
        #expect(scroll.verticalScroller is ChromeScroller)
        #expect(scroll.horizontalScroller is ChromeScroller)

        hosting.rootView = tall.frame(width: 300, height: 150)
        hosting.layoutSubtreeIfNeeded()
        #expect(scroll.verticalScroller is ChromeScroller)
    }

    @Test(
        "A SwiftUI scroll view stops dead at its ends, also after an update, with or without the app's scrollers",
        arguments: [true, false]
    )
    func stopsAtEnds(chrome: Bool) throws {
        func view(height: CGFloat) -> AnyView {
            let content = Color.clear.frame(height: 2000)
            return AnyView(
                ScrollView {
                    if chrome { content.chromeScrollers() } else { content.stopsScrollAtEnds() }
                }
                .scrollBounceBehavior(.always)
                .frame(width: 300, height: height)
            )
        }
        let hosting = NSHostingView(rootView: view(height: 200))
        hosting.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = OffscreenWindow(size: hosting.frame.size)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        let scroll = try #require(descendants(of: hosting).compactMap { $0 as? NSScrollView }.first)
        #expect(scroll.verticalScrollElasticity == .none)
        #expect(scroll.horizontalScrollElasticity == .none)
        #expect((scroll.verticalScroller is ChromeScroller) == chrome)

        hosting.rootView = view(height: 150)
        hosting.layoutSubtreeIfNeeded()
        #expect(scroll.verticalScrollElasticity == .none)

        // SwiftUI sets it again on an update that does not reach the content.
        scroll.verticalScrollElasticity = .allowed
        scroll.horizontalScrollElasticity = .allowed
        #expect(scroll.verticalScrollElasticity == .none)
        #expect(scroll.horizontalScrollElasticity == .none)
    }
}
