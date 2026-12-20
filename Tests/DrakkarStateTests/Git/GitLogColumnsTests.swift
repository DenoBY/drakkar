import Testing

@testable import DrakkarState

@Suite("Git log columns")
struct GitLogColumnsTests {
    @Test("Hidden at the start, the branches column is closed already")
    func startsHidden() {
        let columns = GitLogColumns(wantedTree: 240, treeHidden: true)
        #expect(columns.isTreeHidden && columns.isTreeClosed)
        #expect(columns.wantedTree == 240)
    }

    @Test("Without a slide the column closes and opens at once; the same state again changes nothing")
    func atOnce() {
        var columns = GitLogColumns()
        let hid = columns.hideTree(true, slides: false)
        #expect(hid)
        #expect(columns.isTreeHidden && columns.isTreeClosed)
        let hidAgain = columns.hideTree(true, slides: false)
        #expect(!hidAgain)
        let shown = columns.hideTree(false, slides: false)
        #expect(shown)
        #expect(!columns.isTreeHidden && !columns.isTreeClosed)
    }

    @Test("A hiding slide closes the column at its end; a showing one opens it at its start")
    func slides() {
        var columns = GitLogColumns()
        let hid = columns.hideTree(true, slides: true)
        #expect(hid)
        #expect(columns.isTreeHidden && !columns.isTreeClosed)
        let closed = columns.slideEnded(hiding: true)
        #expect(closed)
        #expect(columns.isTreeClosed)
        let shown = columns.hideTree(false, slides: true)
        #expect(shown)
        #expect(!columns.isTreeClosed)
        let closedByShowing = columns.slideEnded(hiding: false)
        #expect(!closedByShowing)
        #expect(!columns.isTreeClosed)
    }

    @Test("A hiding slide that ends after the column was shown again leaves it open")
    func shownWhileSliding() {
        var columns = GitLogColumns()
        _ = columns.hideTree(true, slides: true)
        _ = columns.hideTree(false, slides: true)
        let closed = columns.slideEnded(hiding: true)
        #expect(!closed)
        #expect(!columns.isTreeHidden && !columns.isTreeClosed)
    }
}
