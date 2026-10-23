import AppKit
import Testing

@testable import DrakkarUI

/// A stack of a box whose commit rows, between a head and a foot row, scroll, over a fixed note.
@MainActor
private struct Stack {
    let box = DialogBox(padding: NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10))
    let note = NSView()
    let body: StackBody

    init(commits count: Int) {
        let row = { (height: CGFloat) in (NSView() as NSView, height) }
        box.set([row(24)] + (0..<count).map { _ in row(24) } + [row(24)], list: (1..<1 + count, 5))
        body = StackBody([
            .init(view: box, gapBefore: 0),
            .init(view: note, gapBefore: 12, height: 200),
        ])
    }
}

@MainActor
@Test("A stacked body gives up height only from its list, down to five rows, and keeps the rest whole")
func stackShrinksOnlyItsList() {
    let stack = Stack(commits: 50)
    let body = stack.body
    #expect(body.fitsShorterHeight)
    let full = body.height(forWidth: 500)
    let shortest = body.shortestHeight(forWidth: 500)
    #expect(full - shortest == CGFloat(45 * 24))

    body.frame = NSRect(x: 0, y: 0, width: 500, height: shortest + 100)
    body.layoutSubtreeIfNeeded()
    #expect(stack.note.frame.height == 200)
    #expect(stack.note.frame.maxY == body.bounds.height)
    #expect(stack.box.frame.height == stack.box.shortestHeight(forWidth: stack.box.frame.width) + 100)
    let list = stack.box.subviews.compactMap { $0 as? NSScrollView }.first
    #expect(list?.frame.height == CGFloat(5 * 24 + 100))
    #expect(list?.documentView?.frame.height == CGFloat(50 * 24))

    let short = Stack(commits: 3).body
    #expect(short.height(forWidth: 500) == short.shortestHeight(forWidth: 500))
}
