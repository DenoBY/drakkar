import AppKit
import SwiftUI

extension View {
    /// Gives the SwiftUI `ScrollView` this content lies in the app's ``ChromeScroller``s.
    ///
    /// They lie over the content and take no width from it in every scroller style, so the content's own padding
    /// keeps its text off their strip. Apply it to the content inside the `ScrollView`.
    func chromeScrollers() -> some View {
        background(ChromeScrollersArea(swapsScrollers: true))
    }

    /// Stops the SwiftUI `ScrollView` this content lies in dead at its ends, for one that shows no scrollers.
    ///
    /// ``chromeScrollers()`` does this too. Apply it to the content inside the `ScrollView`.
    func stopsScrollAtEnds() -> some View {
        background(ChromeScrollersArea(swapsScrollers: false))
    }
}

/// An empty view that puts ``ChromeScroller``s on the scroll view it lies in.
private struct ChromeScrollersArea: NSViewRepresentable {
    let swapsScrollers: Bool

    func makeNSView(context: Context) -> ChromeScrollersView {
        ChromeScrollersView()
    }

    func updateNSView(_ view: ChromeScrollersView, context: Context) {
        view.swapsScrollers = swapsScrollers
        view.install()
    }
}

/// The view of ``ChromeScrollersArea``: swaps the enclosing scroll view's scrollers once it is in one.
final class ChromeScrollersView: NSView {
    var swapsScrollers = true

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        install()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func install() {
        guard let scroll = enclosingScrollView else { return }
        // `scrollBounceBehavior` has no value that never bounces.
        scroll.stopsAtEnds()
        guard swapsScrollers else { return }
        if !(scroll.verticalScroller is ChromeScroller) { scroll.verticalScroller = ChromeScroller() }
        if !(scroll.horizontalScroller is ChromeScroller) { scroll.horizontalScroller = ChromeScroller() }
    }
}
