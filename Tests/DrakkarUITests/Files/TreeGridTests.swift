import AppKit
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Tree grid of Files and Review")
struct TreeGridTests {
    /// A Files tree row of `name` at `depth`, laid out 240 wide.
    private func cell(_ name: String, depth: Int, folder: Bool) -> TreeCell {
        let row = FileTreeRow(
            id: folder ? name + "/" : name,
            name: name,
            depth: depth,
            isFolder: folder,
            isExpanded: folder
        )
        let cell = TreeCell()
        cell.show(row, isActive: false, highlight: nil, menuOpen: false)
        cell.frame = NSRect(x: 0, y: 0, width: 240, height: FilesMetrics.treeRowHeight)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func chevron(_ cell: TreeCell) -> NSRect? {
        cell.subviews.first { $0 is IconView && !$0.isHidden }?.frame
    }

    private func icon(_ cell: TreeCell) -> NSRect? {
        cell.subviews.first { $0 is FileIconView }?.frame
    }

    private func name(_ cell: TreeCell, _ text: String) -> NSRect? {
        cell.subviews.first { ($0 as? TextLabel)?.stringValue == text }?.frame
    }

    @Test("Files: a chevron at 6 + 16 per level and 3 to the icon stands centred under its parent's icon")
    func filesChevronUnderParentIcon() throws {
        let top = cell(".drakkar", depth: 0, folder: true)
        let middle = cell("workspace", depth: 1, folder: true)
        let file = cell("setup.sh", depth: 2, folder: false)
        let sibling = cell("hooks", depth: 2, folder: true)

        #expect(try #require(chevron(top)).minX == 6)
        #expect(try #require(icon(top)).minX == 19)
        #expect(try #require(name(top, ".drakkar")).minX == 38)
        #expect(try #require(chevron(middle)).midX == (try #require(icon(top))).midX)
        #expect(try #require(chevron(sibling)).midX == (try #require(icon(middle))).midX)
        #expect(try #require(icon(middle)).midX == 43)
        // A file has no chevron; its icon keeps the folders' column of its level.
        #expect(chevron(file) == nil)
        #expect(try #require(icon(file)).minX == (try #require(icon(sibling))).minX)
        #expect(try #require(name(file, "setup.sh")).minX == 70)
    }

    @Test("Review: a child's chevron stands centred under its parent's icon, as in Files")
    func reviewChevronUnderParentIcon() {
        for depth in 0...2 {
            let parentIconMid =
                TreeRowPainter.rowStart(depth) + ReviewMetrics.chevron + ReviewMetrics.chevronGap + FileIcon.slot / 2
            #expect(TreeRowPainter.rowStart(depth + 1) + ReviewMetrics.chevron / 2 == parentIconMid)
        }
    }
}
