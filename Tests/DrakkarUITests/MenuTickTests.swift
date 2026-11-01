import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The ✓ of a menu's current choice")
struct MenuTickTests {
    private func laidOut(_ item: MenuItem) -> MenuRowView {
        let row = MenuRowView(item: item, entryIndex: 0)
        row.frame = NSRect(x: 0, y: 0, width: 260, height: 28)
        row.layoutSubtreeIfNeeded()
        return row
    }

    private func label(_ text: String, in row: MenuRowView) -> TextLabel? {
        row.subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue == text }
    }

    @Test("Stands left of the title, and a row without it keeps its room, so the titles line up")
    func leftOfTitle() throws {
        var current = MenuItem("Todo")
        current.tick = true
        var other = MenuItem("Done")
        other.tick = false
        let ticked = laidOut(current)
        let unticked = laidOut(other)
        let tick = try #require(label("✓", in: ticked))
        let title = try #require(label("Todo", in: ticked))
        let otherTitle = try #require(label("Done", in: unticked))
        #expect(tick.frame.maxX <= title.frame.minX)
        #expect(title.frame.minX == otherTitle.frame.minX)
    }

    @Test("Takes the icon's column, so a ticked row and a row with an icon start their titles together")
    func sameColumnAsIcon() throws {
        var group = MenuItem("Clients")
        group.tick = true
        let ticked = laidOut(group)
        let action = laidOut(MenuItem("New group…", icon: .plus))
        let title = try #require(label("Clients", in: ticked))
        let actionTitle = try #require(label("New group…", in: action))
        #expect(title.frame.minX == actionTitle.frame.minX)
    }
}
