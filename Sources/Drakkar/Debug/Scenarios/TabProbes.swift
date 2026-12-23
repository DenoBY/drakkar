#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// The tab strip of a project window as the user sees it: the tabs left to right, ▾, "+".
struct TabStripProbe {
    let strip: TabStripView
    /// The part of the strip that scrolls sideways.
    let scroller: TabScroller
    /// The ▾ after a strip whose tabs do not fit.
    let overflow: TabOverflowButton
    /// The "+" of a new tab.
    let newTab: ChromeButton
    /// The tabs in strip order; the one being dragged, if any, too.
    let tabs: [NSView]

    /// True when ▾ shows: some tab is out of sight.
    var overflows: Bool {
        !overflow.isHiddenOrHasHiddenAncestor && contentWidth > scroller.bounds.width + 0.5
    }

    /// The width of all the tabs side by side.
    var contentWidth: CGFloat {
        tabs.map(\.frame.maxX).max() ?? 0
    }

    /// How far the strip is scrolled from its start.
    var offset: CGFloat {
        scroller.bounds.minX
    }

    /// The part of the tabs the strip shows, in the scroller's coordinates.
    var visible: ClosedRange<CGFloat> {
        scroller.bounds.minX...scroller.bounds.maxX
    }

    /// True when all of `tab` is in sight.
    func shows(_ tab: NSView) -> Bool {
        visible.contains(tab.frame.minX + 0.5) && visible.contains(tab.frame.maxX - 0.5)
    }
}

extension UIProbe {
    /// The tab strip of `window`.
    func tabStrip(in window: NSWindow) throws(ScenarioCheckFailure) -> TabStripProbe {
        let all = views(in: window)
        guard let strip = all.compactMap({ $0 as? TabStripView }).first else {
            throw ScenarioCheckFailure(expected: "a tab strip", actual: summary(of: window))
        }
        let inside = Self.subtree(strip)
        guard let scroller = inside.compactMap({ $0 as? TabScroller }).first,
            let overflow = inside.compactMap({ $0 as? TabOverflowButton }).first,
            let newTab = inside.compactMap({ $0 as? ChromeButton }).first(where: {
                $0.toolTip?.hasPrefix("New tab") == true
            })
        else {
            throw ScenarioCheckFailure(expected: "the strip's scroller, ▾ and +", actual: "a strip without them")
        }
        // A tab is a private view of the strip: the direct children of the scroller are the tabs.
        let tabs = scroller.subviews.filter { String(describing: type(of: $0)) == "TabButton" }
            .sorted { $0.frame.minX < $1.frame.minX }
        return TabStripProbe(strip: strip, scroller: scroller, overflow: overflow, newTab: newTab, tabs: tabs)
    }

    /// The tab of the strip named `name`, whole: its file or the title of its pane.
    func tab(_ name: String, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        let tabs = try tabStrip(in: window).tabs
        // A tab of an agent shows its glyph before its title.
        let named = tabs.first { tab in
            Self.isOnScreen(tab) && Self.subtree(tab).contains { ($0 as? NSTextField)?.stringValue == name }
        }
        guard let tab = named else {
            throw ScenarioCheckFailure(
                expected: "a tab “\(name)” in the strip",
                actual: "tabs: \(tabs.map { title(of: $0) }.joined(separator: " | "))"
            )
        }
        return tab
    }

    /// True for a tab whose next file takes its place: its name is in italics.
    func isPreview(_ tab: NSView) -> Bool {
        let name = Self.subtree(tab).compactMap { $0 as? NSTextField }.first { !$0.stringValue.isEmpty }
        return name?.font?.fontDescriptor.symbolicTraits.contains(.italic) == true
    }

    /// The items of the pop-up menus open in `window`, top to bottom.
    func menuItems(in window: NSWindow) -> [NSView] {
        views(in: window).compactMap { $0 as? PopupMenu }.flatMap(Self.subtree)
            .filter { $0.accessibilityRole() == .menuItem && !$0.isHiddenOrHasHiddenAncestor }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// The name a tab shows.
    func title(of tab: NSView) -> String {
        Self.subtree(tab).compactMap { $0 as? NSTextField }.map(\.stringValue)
            .first { !$0.isEmpty && !$0.hasSuffix(" panes") } ?? ""
    }

    /// The × of a tab, or an unsaved file's dot in its place.
    func closeButton(of tab: NSView) throws(ScenarioCheckFailure) -> ChromeButton {
        guard let close = Self.subtree(tab).compactMap({ $0 as? ChromeButton }).first(where: { $0.style == .tabClose })
        else {
            throw ScenarioCheckFailure(expected: "the × of the tab \(title(of: tab))", actual: "a tab without one")
        }
        return close
    }
}

extension UserInput {
    /// Turns the scroll wheel (or swipes on the trackpad) over the middle of `view`: the event goes to
    /// the view the window finds there, which passes it up to the one that scrolls.
    ///
    /// - Parameters:
    ///   - view: The view under the pointer.
    ///   - lines: How far: positive scrolls up (towards the start of a sideways strip).
    /// - Throws: ``ScenarioCheckFailure`` when the view is in no window or the event cannot be made.
    func scrollWheel(over view: NSView, lines: Int32) throws(ScenarioCheckFailure) {
        guard let window = view.window, let content = window.contentView else {
            throw ScenarioCheckFailure(expected: "the view in a window", actual: "a view without one")
        }
        // In window coordinates, which `hitTest` of the content view takes: its superview's.
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        guard
            let cgEvent = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .line,
                wheelCount: 1,
                wheel1: lines,
                wheel2: 0,
                wheel3: 0
            ),
            let event = NSEvent(cgEvent: cgEvent),
            let target = content.hitTest(point)
        else {
            throw ScenarioCheckFailure(expected: "a scroll event over the view", actual: "none")
        }
        target.scrollWheel(with: event)
    }
}
#endif
