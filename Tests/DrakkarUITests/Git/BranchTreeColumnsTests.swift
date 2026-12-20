import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Git log branch tree columns and selected corners")
struct BranchTreeColumnsTests {
    @Test("Every row keeps the chevron slot: ★ main and folders share an icon column, a branch in a folder is 16 in")
    func columns() {
        let top = BranchTree.columns(depth: 0)
        let folder = BranchTree.columns(depth: 1)
        let inFolder = BranchTree.columns(depth: 2)
        #expect(top == (8, 30))
        #expect(folder == (24, 46))
        #expect(inFolder.icon - folder.icon == 16)
        // The branch's icon is right of its folder's chevron and icon, not under them.
        #expect(inFolder.icon > folder.chevron + 16)
    }

    @Test("Selected rows next to each other round the block's outer corners; apart, each is a block of its own")
    func corners() {
        let corners = BranchTree.selectionCorners([true, true, true, false, true, false])
        #expect(corners == [.top, [], .bottom, .all, .all, .all])
        #expect(BranchTree.selectionCorners([true, true]) == [.top, .bottom])
        #expect(BranchTree.selectionCorners([]).isEmpty)
    }
}
