import AppKit
import DrakkarUI
import Testing

private func makeSplitView() -> (SplitView, NSView) {
    let first = NSView()
    let splitView = SplitView(pane: first)
    splitView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    return (splitView, first)
}

@Test("A new split view shows its one pane filling the bounds")
func singlePane() {
    let (splitView, first) = makeSplitView()
    #expect(splitView.panes == [first])
    #expect(first.frame == splitView.bounds)
}

@Test("Splitting puts the new pane after the split one, in reading order")
func splitOrder() {
    let (splitView, first) = makeSplitView()
    let right = NSView()
    let below = NSView()
    splitView.split(first, direction: .right, adding: right)
    splitView.split(first, direction: .down, adding: below)
    #expect(splitView.panes == [first, below, right])
}

@Test("A split halves the pane along its direction")
func splitHalves() {
    let (splitView, first) = makeSplitView()
    let right = NSView()
    splitView.split(first, direction: .right, adding: right)
    #expect(abs(first.frame.width - right.frame.width) <= 1)
    #expect(first.frame.height == splitView.bounds.height)
    #expect(right.frame.minX > first.frame.minX)
}

@Test("Removing a pane gives its space to the sibling")
func removeCollapses() {
    let (splitView, first) = makeSplitView()
    let right = NSView()
    splitView.split(first, direction: .right, adding: right)
    splitView.remove(first)
    #expect(splitView.panes == [right])
    #expect(right.frame == splitView.bounds)
}

@Test("Removing a nested pane keeps the order of the others")
func removeNested() {
    let (splitView, first) = makeSplitView()
    let right = NSView()
    let below = NSView()
    splitView.split(first, direction: .right, adding: right)
    splitView.split(right, direction: .down, adding: below)
    splitView.remove(right)
    #expect(splitView.panes == [first, below])
}

@Test("Removing the last pane leaves the split view empty; unknown panes are ignored")
func removeLastAndUnknown() {
    let (splitView, first) = makeSplitView()
    splitView.remove(NSView())
    #expect(splitView.panes == [first])
    splitView.remove(first)
    #expect(splitView.panes.isEmpty)
}

@Test("Ratios are read and set depth-first, outer split first")
func ratios() {
    let (splitView, first) = makeSplitView()
    let right = NSView()
    let below = NSView()
    splitView.split(first, direction: .right, adding: right)
    splitView.split(first, direction: .down, adding: below)
    #expect(splitView.ratios.count == 2)
    #expect(splitView.ratios.allSatisfy { abs($0 - 0.5) < 0.01 })
    splitView.setRatios([0.25, 0.75])
    let ratios = splitView.ratios
    #expect(abs(ratios[0] - 0.25) < 0.01)
    #expect(abs(ratios[1] - 0.75) < 0.01)
    #expect(abs(first.frame.width - (splitView.bounds.width - 1) * 0.25) <= 1)
}

private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

/// A split view with one focusable pane, in a window.
private func makeWindowedSplitView() -> (window: NSWindow, splitView: SplitView) {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    let first = FocusableView()
    let splitView = SplitView(pane: first)
    splitView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    window.contentView?.addSubview(splitView)
    return (window, splitView)
}

@Test("Splitting focuses the new pane while the split view is shown")
func splitFocusesShown() {
    let (window, splitView) = makeWindowedSplitView()
    let first = splitView.panes[0]
    let right = FocusableView()
    splitView.split(first, direction: .right, adding: right)
    #expect(window.firstResponder === right)
}

@Test("A hidden split view takes no focus when it splits or moves focus")
func hiddenSplitTakesNoFocus() {
    let (window, splitView) = makeWindowedSplitView()
    let first = splitView.panes[0]
    let shown = FocusableView()
    window.contentView?.addSubview(shown)
    window.makeFirstResponder(shown)
    splitView.isHidden = true
    let right = FocusableView()
    splitView.split(first, direction: .right, adding: right)
    splitView.focusNext()
    splitView.focus(first)
    #expect(window.firstResponder === shown)
}

@Test("A split that is told not to focus leaves focus where it was")
func splitWithoutFocus() {
    let (window, splitView) = makeWindowedSplitView()
    let first = splitView.panes[0]
    window.makeFirstResponder(first)
    let right = FocusableView()
    splitView.split(first, direction: .right, adding: right, focusing: false)
    #expect(window.firstResponder === first)
}
