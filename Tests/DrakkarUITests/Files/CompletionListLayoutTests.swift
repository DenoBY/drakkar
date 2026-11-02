import AppKit
import Testing

@testable import DrakkarUI

struct CompletionListLayoutTests {
    private let visible = FilesMetrics.completionVisibleRows
    private let row = FilesMetrics.completionRow

    @Test("The popup is as tall as the rows in view, and shrinks when filtering leaves fewer")
    func heightFollowsRows() {
        let long = CompletionListLayout(count: 40, selected: 0, previousFirst: 0)
        let filtered = CompletionListLayout(count: 4, selected: 0, previousFirst: long.first)
        #expect(long.rows == visible)
        #expect(filtered.rows == 4)
        #expect(long.height - filtered.height == CGFloat(visible - 4) * row)
        #expect(filtered.listBottom == CompletionListLayout.inset + 4 * row)
    }

    @Test("The first row starts at the top, whatever the list was scrolled to before")
    func listStartsAtTop() {
        let scrolled = CompletionListLayout(count: 40, selected: 20, previousFirst: 0)
        #expect(scrolled.first == 20 - visible + 1)
        let filtered = CompletionListLayout(count: 6, selected: 5, previousFirst: scrolled.first)
        #expect(filtered.first == 0)
        #expect(filtered.visibleItems == 0..<6)
        #expect(filtered.item(atY: CompletionListLayout.inset) == 0)
        #expect(filtered.item(atY: filtered.listBottom) == nil)
    }

    @Test("Moving the selection scrolls just enough to keep it in view")
    func selectionInView() {
        let down = CompletionListLayout(count: 20, selected: visible, previousFirst: 0)
        #expect(down.first == 1)
        let up = CompletionListLayout(count: 20, selected: 0, previousFirst: down.first)
        #expect(up.first == 0)
        #expect(CompletionListLayout(count: 0, selected: 0, previousFirst: 3).rows == 0)
    }

    @Test("Only a pointer that changed place counts as moved, from where it stood when the list opened")
    func pointerMotion() {
        var pointer = CompletionPointerMotion(at: NSPoint(x: 10, y: 20))
        let moves = [(10, 20), (11, 20), (11, 20), (10, 20)].map { x, y in
            pointer.moved(to: NSPoint(x: x, y: y))
        }
        #expect(moves == [false, true, false, true])
    }
}
