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
