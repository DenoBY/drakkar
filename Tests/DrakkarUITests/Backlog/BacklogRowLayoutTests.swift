import AppKit
import DrakkarModel
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A Backlog row keeps its title clear of the columns on its right")
struct BacklogRowLayoutTests {
    private let task = BacklogTask(
        number: 3,
        title: "The editor reads .editorconfig: indent, line breaks, final newline",
        label: .feature,
        createdAt: Date()
    )

    private func laidOut(width: CGFloat, look: BacklogRowLook) -> BacklogRowView {
        let row = BacklogRowView(frame: NSRect(x: 0, y: 0, width: width, height: BacklogMetrics.rowHeight))
        row.show(task, look: look, isSelected: false)
        row.layoutSubtreeIfNeeded()
        return row
    }

    private func label(_ text: String, in row: BacklogRowView) -> NSView? {
        row.subviews.first { ($0 as? NSTextField)?.stringValue == text }
    }

    /// Every visible view besides the title starts after it ends or ends before it starts.
    private func expectTitleClear(_ row: BacklogRowView) throws {
        let title = try #require(label(task.title, in: row))
        #expect(title.frame.maxX <= row.bounds.width)
        for view in row.subviews where view !== title && !view.isHidden && view.frame.width > 0 {
            #expect(!view.frame.intersects(title.frame), "\(view) overlaps the title")
        }
    }

    @Test("A narrow Todo row drops the time rather than draw it over the title", arguments: [260, 300, 360])
    func narrowTodo(width: CGFloat) throws {
        let row = laidOut(width: width, look: BacklogRowLook(when: "Yesterday"))
        try expectTitleClear(row)
        let title = try #require(label(task.title, in: row))
        #expect(title.frame.width > 0)
    }

    @Test("A narrow row in progress keeps the title clear of its workspace and status")
    func narrowInProgress() throws {
        let look = BacklogRowLook(place: "editorconfig", status: .working, when: "3 h")
        try expectTitleClear(laidOut(width: 420, look: look))
    }

    @Test("A wide row shows the time in its column")
    func wideTodo() throws {
        let row = laidOut(width: 900, look: BacklogRowLook(when: "Yesterday"))
        try expectTitleClear(row)
        let time = try #require(label("Yesterday", in: row))
        #expect(time.frame.width == BacklogMetrics.timeColumn)
        #expect(time.frame.maxX == row.bounds.width - BacklogMetrics.rowPadding)
    }
}
