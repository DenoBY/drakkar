import CoreGraphics
import DrakkarUI
import Testing

private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

@Test("A 2x2 grid: each side finds the adjacent pane, the edges find none")
func grid() {
    // 0 1
    // 2 3
    let frames = [rect(0, 0, 100, 100), rect(101, 0, 100, 100), rect(0, 101, 100, 100), rect(101, 101, 100, 100)]
    #expect(PaneNavigation.neighbour(of: 0, on: .right, in: frames) == 1)
    #expect(PaneNavigation.neighbour(of: 0, on: .down, in: frames) == 2)
    #expect(PaneNavigation.neighbour(of: 3, on: .left, in: frames) == 2)
    #expect(PaneNavigation.neighbour(of: 3, on: .up, in: frames) == 1)
    #expect(PaneNavigation.neighbour(of: 0, on: .left, in: frames) == nil)
    #expect(PaneNavigation.neighbour(of: 0, on: .up, in: frames) == nil)
    #expect(PaneNavigation.neighbour(of: 3, on: .right, in: frames) == nil)
    #expect(PaneNavigation.neighbour(of: 3, on: .down, in: frames) == nil)
}

@Test("Uneven splits: the neighbour holding the centre line wins")
func uneven() {
    // A tall left pane (0) beside a short top-right (1) and a tall bottom-right (2).
    let frames = [rect(0, 0, 100, 300), rect(101, 0, 100, 60), rect(101, 61, 100, 239)]
    // Pane 0's centre line is y = 150: it lies in pane 2.
    #expect(PaneNavigation.neighbour(of: 0, on: .right, in: frames) == 2)
    #expect(PaneNavigation.neighbour(of: 1, on: .left, in: frames) == 0)
    #expect(PaneNavigation.neighbour(of: 2, on: .up, in: frames) == 1)
}

@Test("Nested splits: a diagonal pane is no neighbour, the nearest on the line is")
func nested() {
    // Left column: 0 over 1. Right: 2, and a split of 3 beside 4 below it.
    let frames = [
        rect(0, 0, 100, 100), rect(0, 101, 100, 100), rect(101, 0, 200, 100),
        rect(101, 101, 99, 100), rect(201, 101, 100, 100),
    ]
    #expect(PaneNavigation.neighbour(of: 0, on: .right, in: frames) == 2)
    #expect(PaneNavigation.neighbour(of: 1, on: .right, in: frames) == 3)
    #expect(PaneNavigation.neighbour(of: 4, on: .left, in: frames) == 3)
    #expect(PaneNavigation.neighbour(of: 4, on: .up, in: frames) == 2)
    #expect(PaneNavigation.neighbour(of: 0, on: .down, in: frames) == 1)
    #expect(PaneNavigation.neighbour(of: 3, on: .left, in: frames) == 1)
}

@Test("A single pane or a bad index has no neighbour")
func none() {
    #expect(PaneNavigation.neighbour(of: 0, on: .left, in: [rect(0, 0, 10, 10)]) == nil)
    #expect(PaneNavigation.neighbour(of: 5, on: .left, in: []) == nil)
}
