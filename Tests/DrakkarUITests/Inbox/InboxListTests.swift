import AppKit
import DrakkarModel
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("The Inbox's list")
struct InboxListTests {
    @MainActor
    private final class Rig {
        let bench: BenchProject
        let inbox: InboxStore
        let column: InboxListColumn
        let window: NSWindow
        let question: InboxItem
        let today: InboxItem
        let yesterday: InboxItem

        init() throws {
            let bench = try BenchProject(name: "billing", app: BenchProject.app)
            let app = try #require(bench.app)
            self.bench = bench
            inbox = app.inbox
            let now = Date()
            let midnight = Calendar.current.startOfDay(for: now)
            let hour: TimeInterval = 3600
            question = Rig.item("Question", now - 72 * hour, .question(options: [], answer: nil))
            today = Rig.item("Today", now, .report(plan: [], startedTasks: []))
            yesterday = Rig.item("Yesterday", midnight - 6 * hour, .report(plan: [], startedTasks: []))
            inbox.items = [today, yesterday, question]
            inbox.screenOpened()
            column = InboxListColumn(store: app)
            window = Bench.window(with: column, size: NSSize(width: InboxMetrics.listWidth, height: 600))
            column.onSelect = { [weak self] id in
                self?.inbox.select(id)
                self?.show()
            }
            show()
        }

        private static func item(_ title: String, _ date: Date, _ kind: InboxItem.Kind) -> InboxItem {
            InboxItem(
                id: UUID(),
                automationID: UUID(),
                automationName: "Log check",
                createdAt: date,
                title: title,
                kind: kind
            )
        }

        func show() {
            column.render()
            Bench.settle(window)
        }

        func press(_ keyCode: UInt16) throws {
            column.keyView.keyDown(with: try Bench.key(keyCode, ""))
        }

        private var listed: [NSView] {
            column.keyView.subviews.filter { !$0.isHidden }.sorted { $0.frame.minY < $1.frame.minY }
        }
        var headings: [ListHeadingView] { listed.compactMap { $0 as? ListHeadingView } }
        var rows: [InboxRowView] { listed.compactMap { $0 as? InboxRowView } }

        var texts: [String] {
            listed.compactMap { view in
                (view as? ListHeadingView)?.title ?? (view as? InboxRowView)?.accessibilityLabel()
            }
        }

        func labels(of row: InboxRowView) -> [String] {
            row.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        }
    }

    @Test("Questions come under their heading, then the days; a row under a day shows the clock alone")
    func groups() throws {
        let rig = try Rig()
        defer { rig.bench.remove() }
        #expect(rig.texts == ["NEEDS AN ANSWER", "Question", "TODAY", "Today", "YESTERDAY", "Yesterday"])
        let now = Date()
        let rows = rig.rows
        try #require(rows.count == 3)
        #expect(rig.labels(of: rows[0]).contains(InboxFormat.rowTime(rig.question.createdAt, now: now)))
        let clock = InboxFormat.rowTime(rig.yesterday.createdAt, now: now, isUnderDay: true)
        #expect(clock != InboxFormat.rowTime(rig.yesterday.createdAt, now: now))
        #expect(rig.labels(of: rows[2]).contains(clock))
    }

    @Test("↑↓ and ⌘A go through the groups")
    func keysCrossHeadings() throws {
        let rig = try Rig()
        defer { rig.bench.remove() }
        #expect(rig.inbox.selectedID == rig.question.id)
        try rig.press(BacklogKey.down)
        #expect(rig.inbox.selectedID == rig.today.id)
        try rig.press(BacklogKey.down)
        #expect(rig.inbox.selectedID == rig.yesterday.id)
        try rig.press(BacklogKey.up)
        #expect(rig.inbox.selectedID == rig.today.id)
        rig.column.keyView.selectAll(nil)
        #expect(rig.column.selectedRows == [rig.question.id, rig.today.id, rig.yesterday.id])
    }

    @Test("A click on a heading selects nothing and leaves the list the keyboard")
    func headingTakesNoClick() throws {
        let rig = try Rig()
        defer { rig.bench.remove() }
        let heading = try #require(rig.headings.last)
        heading.mouseDown(with: try #require(Self.click))
        #expect(rig.inbox.selection.ids == [rig.question.id])
        #expect(rig.window.firstResponder === rig.column.keyView)
    }

    @Test("Archive has no headings")
    func archiveIsFlat() throws {
        let rig = try Rig()
        defer { rig.bench.remove() }
        for index in rig.inbox.items.indices { rig.inbox.items[index].archivedAt = Date() }
        rig.inbox.setView(.archive)
        rig.show()
        #expect(rig.texts == ["Today", "Yesterday", "Question"])
    }

    private static var click: NSEvent? {
        NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )
    }
}
