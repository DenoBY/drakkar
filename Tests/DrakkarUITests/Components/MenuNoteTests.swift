import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The note on the right of a menu row")
struct MenuNoteTests {
    private func laidOut(_ item: MenuItem, width: CGFloat = Metrics.rowMenuWidth) -> MenuRowView {
        let row = MenuRowView(item: item, entryIndex: 0)
        row.frame = NSRect(x: 0, y: 0, width: width, height: 28)
        row.layoutSubtreeIfNeeded()
        return row
    }

    private func label(_ text: String, in row: MenuRowView) -> TextLabel? {
        row.subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue == text }
    }

    @Test("A long note gives way to a short title, which stays whole")
    func shortTitleStaysWhole() throws {
        var item = MenuItem("Delete", icon: .trash)
        item.note = "checked out in a worktree somewhere far"
        let row = laidOut(item)
        let title = try #require(label("Delete", in: row))
        let note = try #require(label(item.note ?? "", in: row))
        #expect(title.frame.width >= title.fittingWidth)
        #expect(note.frame.width < note.fittingWidth)
        #expect(title.frame.maxX <= note.frame.minX)
    }

    @Test("A long title and a long note share the row: each keeps some of it")
    func longTitleShares() throws {
        let name = "feature/a-branch-with-a-very-long-name-indeed"
        var item = MenuItem(name, icon: .branch)
        item.note = "in workspace a-workspace-with-a-long-name"
        let row = laidOut(item)
        let title = try #require(label(name, in: row))
        let note = try #require(label(item.note ?? "", in: row))
        #expect(title.frame.width < title.fittingWidth)
        #expect(note.frame.width > row.frame.width / 4)
        #expect(title.frame.maxX <= note.frame.minX)
    }
}
