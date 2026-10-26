import AppKit
import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Rollback tree")
struct RollbackTreeTests {
    @Test("The file rows end before the scroller, not under it")
    func rowsBesideTheScroller() throws {
        let files = (0..<40).map { ReviewFile(path: "src/Order\($0).php", kind: .modified, additions: 1, deletions: 1) }
        let tree = RollbackTree(files: files, checked: Set(files.map(\.path)))
        tree.frame = NSRect(x: 0, y: 0, width: 500, height: tree.height(forWidth: 500))
        tree.layoutSubtreeIfNeeded()
        let scroll = try #require(tree.subviews.lazy.compactMap { $0 as? NSScrollView }.first)
        let list = try #require(scroll.documentView)
        #expect(scroll.contentSize.width < scroll.frame.width)
        #expect(list.frame.width == scroll.contentSize.width)
    }
}
