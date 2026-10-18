import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A missing workspace's block")
struct MissingWorkspaceRowTests {
    private func row(links: [String]) -> WorkspaceRowView {
        let row = WorkspaceRowView()
        row.show(
            WorkspaceRowContent(
                name: "sidebar-workspaces-empty-line",
                note: "missing · folder not found",
                status: .idle,
                noteColor: Theme.Color.statusError,
                isCurrent: true,
                diff: nil,
                hint: nil
            )
        )
        row.showLinks(links.map { RowAction(title: $0, hint: "") {} })
        return row
    }

    private func layOut(_ row: WorkspaceRowView, width: CGFloat) {
        row.frame = NSRect(x: 0, y: 0, width: width, height: row.height(forWidth: width))
        row.layoutSubtreeIfNeeded()
    }

    @Test("Name, missing and the links make one 62-point block, the links in the name's column")
    func block() throws {
        let row = row(links: ["Forget", "Show where it was"])
        #expect(row.height(forWidth: 300) == 62)
        layOut(row, width: 300)
        let links = try #require(row.subviews.first { $0 is RowActionsView })
        #expect(!links.isHidden)
        #expect(links.frame.minY == 40)
        let buttons = links.subviews.compactMap { $0 as? ChromeButton }
        #expect(buttons.map(\.title) == ["Forget", "Show where it was"])
        #expect(buttons.first?.frame.minX == 30)
        let dot = try #require(row.subviews.first { $0 is StatusDotView })
        #expect(dot.frame.midY == CGFloat(13))
    }

    @Test("A narrow sidebar wraps the links and the block grows with them")
    func wraps() {
        let row = row(links: ["Forget", "Show where it was"])
        #expect(row.height(forWidth: 110) == CGFloat(82))
    }

    @Test("Without links the row is an ordinary 44-point row")
    func noLinks() {
        let row = row(links: ["Forget"])
        row.showLinks([])
        #expect(row.height(forWidth: 300) == 44)
        #expect(row.subviews.first { $0 is RowActionsView }?.isHidden == true)
    }
}
