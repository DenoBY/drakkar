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
    private var watchedScroll: NSScrollView?
    /// SwiftUI sets its scroll view's elasticity again on updates that do not reach this view.
    private var elasticityWatches: [NSKeyValueObservation] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        install()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func install() {
        guard let scroll = enclosingScrollView else { return }
        // `scrollBounceBehavior` has no value that never bounces.
        scroll.stopsAtEnds()
        watchElasticity(of: scroll)
        guard swapsScrollers else { return }
        if !(scroll.verticalScroller is ChromeScroller) { scroll.verticalScroller = ChromeScroller() }
        if !(scroll.horizontalScroller is ChromeScroller) { scroll.horizontalScroller = ChromeScroller() }
    }

    private func watchElasticity(of scroll: NSScrollView) {
        guard watchedScroll !== scroll else { return }
        watchedScroll = scroll
        // AppKit calls its setters on the main thread, and KVO tells on the thread of the setter.
        elasticityWatches = [
            scroll.observe(\.verticalScrollElasticity) { scroll, _ in
                MainActor.assumeIsolated {
                    if scroll.verticalScrollElasticity != .none { scroll.verticalScrollElasticity = .none }
                }
            },
            scroll.observe(\.horizontalScrollElasticity) { scroll, _ in
                MainActor.assumeIsolated {
                    if scroll.horizontalScrollElasticity != .none { scroll.horizontalScrollElasticity = .none }
                }
            },
        ]
    }

}
