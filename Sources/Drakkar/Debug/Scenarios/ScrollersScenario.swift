#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// The app's scrollers over a long file tree and a long file: hidden at rest, shown by the wheel, then gone;
/// wide under the pointer; a click on the track jumps there; in the Files panel at the right rail's divider, over
/// the code clear of the text.
enum ScrollersScenario {
    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Components/ChromeScroller.swift",
            "Sources/DrakkarUI/Components/ChromeScrollView.swift",
            "Sources/DrakkarUI/Components/ChromeScrollers.swift",
            "Sources/DrakkarUI/Sidebar/SidebarView.swift",
            "Sources/DrakkarUI/Files/FilesSidebarView.swift",
        ),
        summary: "Scrollers over the content: hidden at rest, shown by the wheel, wide under the pointer, at the edge"
    ) { s in
        let files = (1...120).map { String(format: "file%03d.txt", $0) }
        let repo = try await s.prepare("Make shop with \(files.count) files") {
            let repo = try await s.disk.makeGitRepository("shop")
            let text = (1...400).map { "line \($0)" }.joined(separator: "\n") + "\n"
            try await s.disk.commit(
                "Add files",
                writing: Dictionary(uniqueKeysWithValues: files.map { ($0, text) }),
                in: repo
            )
            return repo
        }
        // Whatever this Mac's own setting: the setting is pinned in this process only.
        setShowScrollBars("Automatic")
        let window = try await s.openProject(repo)

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            let scroller = try treeScroller(in: window, s: s)
            try s.check(scroller.isScrollable, "a tree too long for the panel", got: "it fits")
            try s.check(!scroller.isShown, "the scroller hidden at rest", got: "shown")
            let panel = try s.found(filesPanel(of: scroller), "the Files panel")
            // Its divider is on the left; the right rail's divider is past its right edge.
            let frame = panel.convert(panel.bounds, to: nil)
            let knob = scroller.convert(scroller.knobFrame, to: nil).maxX
            try s.check(
                frame.maxX - knob == CGFloat(DesignTokens.Size.scrollerInset),
                "the knob \(DesignTokens.Size.scrollerInset) points off the right rail's divider",
                got: "\(frame.maxX - knob) points"
            )
            let row = try s.ui.treeRow(files[0], in: window)
            let rowX = row.convert(row.bounds, to: nil).minX - (frame.minX + 1)
            try s.check(
                rowX == Metrics.sidebarPadding,
                "the row at the sidebar's padding from the divider",
                got: "\(rowX)"
            )
        }
        await s.shot("rest", of: window)

        try await s.step("Scroll the tree with the wheel") {
            let scroller = try treeScroller(in: window, s: s)
            let scroll = try s.found(scroller.superview as? NSScrollView, "the tree's scroll view")
            let middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            try s.user.scroll(at: middle, by: NSSize(width: 0, height: 300), in: window)
        } expect: {
            let scroller = try treeScroller(in: window, s: s)
            try s.check(scroller.isShown, "the scroller shown while scrolling", got: "hidden")
            try s.check(!scroller.isWide, "the thin knob alone", got: "wide")
        }
        await s.shot("wheel", of: window)

        try await s.step("Wait for the fade") {
        } expect: {
            let scroller = try treeScroller(in: window, s: s)
            try s.check(!scroller.isShown, "the scroller gone a moment after the wheel", got: "shown")
        }

        try await s.step("Point at the scroller") {
            let scroller = try treeScroller(in: window, s: s)
            let middle = scroller.convert(NSPoint(x: scroller.bounds.midX, y: scroller.bounds.midY), to: nil)
            try s.user.enter(at: middle, in: window)
        } expect: {
            let scroller = try treeScroller(in: window, s: s)
            try s.check(scroller.isWide, "the track and the wide knob", got: "not wide")
        }
        await s.shot("hover", of: window)

        try await s.step("Click the track three quarters down") {
            let scroller = try treeScroller(in: window, s: s)
            let point = scroller.convert(NSPoint(x: scroller.bounds.midX, y: scroller.bounds.height * 0.75), to: nil)
            try s.user.click(at: point, in: window)
        } expect: {
            let scroller = try treeScroller(in: window, s: s)
            let middle = scroller.knobFrame.midY
            let wanted = scroller.bounds.height * 0.75
            try s.check(abs(middle - wanted) <= 2, "the knob centred on the click, \(wanted)", got: "\(middle)")
        }

        // The jump put it on screen.
        try await s.step("Click \(files[99]) in the tree") {
            try s.user.press(try s.ui.treeRow(files[99], in: window))
        } expect: {
            let editor = try s.ui.editorText(in: window)
            let scroll = try s.found(editor.enclosingScrollView, "the editor's scroll view")
            try s.check(
                scroll.contentSize.width == scroll.frame.width,
                "the caret line and the margin running to the edge, under the scroller",
                got: "\(scroll.contentSize.width) of \(scroll.frame.width)"
            )
            let scroller = try s.found(scroll.verticalScroller as? ChromeScroller, "the editor's scroller")
            try s.check(scroller.isScrollable, "a file too long for the editor", got: "it fits")
            let map = try s.found(scroll.subviews.lazy.compactMap { $0 as? ChangeMapView }.first, "the change map")
            try s.check(
                map.frame.maxX == scroller.frame.minX,
                "the change map just left of the scroller, at \(scroller.frame.minX)",
                got: "ends at \(map.frame.maxX)"
            )
            try s.check(
                scroller.frame.width == CGFloat(DesignTokens.Space.s12),
                "a strip of 12 points",
                got: "\(scroller.frame.width)"
            )
        }
        await s.shot("editor", of: window)

        try await s.step("Turn on Show scroll bars: Always") {
            setShowScrollBars("Always")
        } expect: {
            let scroll = try s.found(try s.ui.editorText(in: window).enclosingScrollView, "the editor's scroll view")
            try requireKnobAtRest(in: scroll, s: s)
        }
        try await waitPastFade()
        try await s.step("Leave the mouse and the wheel alone for a moment") {
        } expect: {
            let scroll = try s.found(try s.ui.editorText(in: window).enclosingScrollView, "the editor's scroll view")
            try requireKnobAtRest(in: scroll, s: s)
        }
        await s.shot("always", of: window)

        try await s.step("Press Return to go to the code and type a line") {
            let editor = try s.ui.editorText(in: window)
            window.makeFirstResponder(editor)
            s.user.type("edited\n", in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(editor.string.contains("edited"), "the new line in the code", got: "not there")
        }
        try await waitPastFade()
        await s.shot("change-mark", of: window)

        try await s.step("Turn Show scroll bars back to Automatic") {
            setShowScrollBars("Automatic")
        } expect: {
            let scroll = try s.found(try s.ui.editorText(in: window).enclosingScrollView, "the editor's scroll view")
            let scroller = try s.found(scroll.verticalScroller as? ChromeScroller, "the editor's scroller")
            try s.check(!scroller.isShown, "the knob hidden at rest again", got: "shown")
        }
    }

    /// Waits past the time a scroller fades in, which a knob kept at rest must outlast.
    private static func waitPastFade() async throws {
        try await Task.sleep(for: ScrollerMetrics.fadeDelay + .milliseconds(500))
    }

    /// Sets the system's "Show scroll bars" for this process only, as the system tells a running app of a change.
    private static func setShowScrollBars(_ value: String) {
        let defaults = UserDefaults.standard
        defaults.setVolatileDomain(
            defaults.volatileDomain(forName: UserDefaults.argumentDomain)
                .merging(["AppleShowScrollBars": value]) { _, new in new },
            forName: UserDefaults.argumentDomain
        )
        NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }

    /// Fails unless the vertical knob shows thin at rest in its usual place, the text as wide as before and the
    /// horizontal scroller, with nothing to scroll, still hidden.
    private static func requireKnobAtRest(in scroll: NSScrollView, s: ScenarioContext) throws {
        let strip = CGFloat(DesignTokens.Space.s12)
        let scroller = try s.found(scroll.verticalScroller as? ChromeScroller, "the editor's scroller")
        try s.check(scroller.isShown, "the knob visible at rest", got: "hidden")
        try s.check(!scroller.isWide, "the thin knob alone", got: "wide")
        try s.check(scroller.frame.width == strip, "the same strip", got: "\(scroller.frame.width)")
        try s.check(
            scroll.contentSize.width == scroll.frame.width,
            "the text as wide as before",
            got: "\(scroll.contentSize.width) of \(scroll.frame.width)"
        )
        let across = try s.found(scroll.horizontalScroller as? ChromeScroller, "the editor's sideways scroller")
        try s.check(!across.isScrollable && !across.isShown, "nothing to scroll sideways, hidden", got: "shown")
    }

    private static func treeScroller(in window: NSWindow, s: ScenarioContext) throws -> ChromeScroller {
        let views = s.ui.views(in: window)
        let sidebar = views.lazy.compactMap { $0 as? FilesSidebarView }.first { !$0.isHiddenOrHasHiddenAncestor }
        let tree = try s.found(sidebar, "the Files sidebar")
        let scrollers = UIProbe.subtree(tree).lazy.compactMap { $0 as? ChromeScroller }
        let vertical = scrollers.first { $0.superview is NSScrollView && $0.frame.height > $0.frame.width }
        return try s.found(vertical, "the tree's scroller")
    }

    /// The Files panel the scroller lies in: the Files tree's superview.
    private static func filesPanel(of scroller: NSView) -> NSView? {
        var view: NSView? = scroller
        while let current = view {
            if current is FilesSidebarView { return current.superview }
            view = current.superview
        }
        return nil
    }
}
#endif
