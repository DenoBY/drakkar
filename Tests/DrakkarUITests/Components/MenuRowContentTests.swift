import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A menu row that shows a view of its owner")
struct MenuRowContentTests {
    private final class Content: NSView, MenuRowContent {
        var lit: [Bool] = []

        func show(isLit: Bool) { lit.append(isLit) }

        override func layout() {
            super.layout()
            toolTip = "feature/drain"
        }
    }

    private func row(tick: Bool, content: Content) -> MenuRowView {
        var item = MenuItem("drain, 2 files")
        item.tick = tick
        item.isCurrent = tick
        item.makeContent = { content }
        let row = MenuRowView(item: item, entryIndex: 0)
        row.frame = NSRect(x: 0, y: 0, width: 300, height: 44)
        row.layoutSubtreeIfNeeded()
        return row
    }

    @Test("The view fills the row over the ✓ column, and the row draws none of its own columns")
    func fillsTheRow() throws {
        let content = Content()
        let row = row(tick: true, content: content)
        #expect(content.frame == row.bounds)
        let labels = row.subviews.compactMap { $0 as? TextLabel }
        #expect(labels.map(\.stringValue) == ["✓"])
        let tick = try #require(labels.first)
        #expect(tick.frame.minX == CGFloat(MenuTick.left))
        #expect(tick.frame.width == MenuTick.column)
        #expect(row.subviews.last === content)
    }

    @Test("The row keeps the highlight, the pointer and VoiceOver, and tells the view when it is lit")
    func rowBehaviour() {
        let content = Content()
        let row = row(tick: true, content: content)
        #expect(row.background == nil)
        row.isHighlighted = true
        #expect(row.background == Theme.Color.surfaceSelected)
        row.isHighlighted = false
        #expect(content.lit == [true, false])
        #expect(row.accessibilityRole() == .menuItem)
        #expect(row.accessibilityLabel() == "drain, 2 files")
        #expect(row.isAccessibilitySelected())
        #expect(row.showsPointingHand)
        #expect(row.toolTip == "feature/drain")
    }

    @Test("A click picks through the row")
    func picks() {
        var picked = 0
        let row = row(tick: false, content: Content())
        row.onPick = { _ in picked += 1 }
        #expect(row.accessibilityPerformPress())
        #expect(picked == 1)
        #expect(!row.isAccessibilitySelected())
    }
}
