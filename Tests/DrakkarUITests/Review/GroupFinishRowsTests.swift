import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Test("The projects of the Merge and pull request dialogs of several repositories are rows with a divider between them")
func groupFinishRowsHaveDividers() {
    let box = GroupRows.box([(name: "api", detail: []), (name: "web", detail: []), (name: "docs", detail: [])])
    box.frame = NSRect(x: 0, y: 0, width: 480, height: box.height(forWidth: 480))
    box.layoutSubtreeIfNeeded()

    let rows = box.subviews.compactMap { $0 as? GroupProjectBoxRow }
    #expect(rows.count == 3)
    #expect(rows.map(\.dividers) == [[], [.top], [.top]])
    #expect(rows.map(\.frame.height) == Array(repeating: ReviewMetrics.groupProjectRow, count: 3))
    // The divider runs across the box; the row's parts keep the box's inset.
    #expect(rows.allSatisfy { $0.frame.minX == 0 && $0.frame.width == 480 })
    #expect(rows.first?.subviews.first?.frame.minX == ReviewMetrics.boxPadding)
    #expect(box.border == Theme.Color.borderControl)
    #expect(box.height(forWidth: 480) == ReviewMetrics.groupProjectRow * 3)
}
