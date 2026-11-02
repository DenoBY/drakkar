import AppKit
import SwiftUI

extension View {
    /// Gives the SwiftUI `ScrollView` this content lies in the app's ``ChromeScroller``s.
    ///
    /// They lie over the content and take no width from it in every scroller style, so the content's own padding
    /// keeps its text off their strip. Apply it to the content inside the `ScrollView`.
    func chromeScrollers() -> some View {
        background(ChromeScrollersArea())
    }
}

/// An empty view that puts ``ChromeScroller``s on the scroll view it lies in.
private struct ChromeScrollersArea: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeScrollersView {
        ChromeScrollersView()
    }

    func updateNSView(_ view: ChromeScrollersView, context: Context) {
        view.install()
    }
}

/// The view of ``ChromeScrollersArea``: swaps the enclosing scroll view's scrollers once it is in one.
final class ChromeScrollersView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        install()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func install() {
        guard let scroll = enclosingScrollView else { return }
        if !(scroll.verticalScroller is ChromeScroller) { scroll.verticalScroller = ChromeScroller() }
        if !(scroll.horizontalScroller is ChromeScroller) { scroll.horizontalScroller = ChromeScroller() }
    }
}
