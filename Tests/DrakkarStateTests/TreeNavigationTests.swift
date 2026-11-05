import DrakkarCore
import Testing

@testable import DrakkarState

@Suite("Tree keyboard moves")
struct TreeNavigationTests {
    private func file(_ path: String) -> ReviewFile {
        ReviewFile(path: path, kind: .modified, additions: 1, deletions: 0)
    }

    private var files: [ReviewFile] {
        [
            file("app/Domains/Ai/Billing/Invoice.php"),
            file("app/Domains/Ai/Billing/Plan.php"),
            file("app/Domains/Ai/Providers/Claude.php"),
            file("app/Domains/Ai/AiTaskService.php"),
            file("tests/Unit/Ai/AiTaskServiceTest.php"),
            file("README.md"),
        ]
    }

    // 0 app/Domains/Ai  1 Billing  2 Invoice.php  3 Plan.php  4 Providers  5 Claude.php
    // 6 AiTaskService.php  7 tests/Unit/Ai  8 AiTaskServiceTest.php  9 README.md
    private func nodes(collapsed: Set<String> = []) -> [TreeNode] {
        ReviewTree.rows(files, collapsed: collapsed).map { $0.node(collapsed: collapsed, openUnversioned: []) }
    }

    private func step(_ key: TreeKey, _ cursor: Int?, collapsed: Set<String> = []) -> TreeStep? {
        TreeNavigation.step(key, from: cursor, in: nodes(collapsed: collapsed))
    }

    @Test("↵ opens and closes a folder, does nothing on a file or without a cursor")
    func enter() {
        #expect(step(.enter, 1) == .collapse(1))
        #expect(step(.enter, 1, collapsed: ["app/Domains/Ai/Billing"]) == .expand(1))
        #expect(step(.enter, 2) == nil)
        #expect(step(.enter, nil) == nil)
    }

    @Test("↑ and ↓ go to the row above and below, files and folders alike, and stop at the ends")
    func upAndDown() {
        #expect(step(.down, 3) == .move(to: 4))
        #expect(step(.up, 4) == .move(to: 3))
        #expect(step(.down, 6) == .move(to: 7))
        #expect(step(.up, 0) == nil)
        #expect(step(.down, 9) == nil)
    }

    @Test("↓ skips what is inside a collapsed folder")
    func downOverCollapsed() {
        let collapsed: Set = ["app/Domains/Ai/Billing"]
        // 0 app/Domains/Ai  1 Billing  2 Providers …
        #expect(step(.down, 1, collapsed: collapsed) == .move(to: 2))
    }

    @Test("Home and End go to the first and the last row")
    func firstAndLast() {
        #expect(step(.first, 5) == .move(to: 0))
        #expect(step(.last, 5) == .move(to: 9))
        #expect(step(.first, 0) == nil)
        #expect(step(.last, 9) == nil)
    }

    @Test("→ opens a closed folder, steps into an open one, and does nothing on a file")
    func right() {
        let collapsed: Set = ["app/Domains/Ai/Providers"]
        #expect(step(.right, 4, collapsed: collapsed) == .expand(4))
        #expect(step(.right, 4) == .move(to: 5))
        #expect(step(.right, 0) == .move(to: 1))
        #expect(step(.right, 5) == nil)
    }

    @Test("← closes an open folder; on a file or a closed folder it steps out to the parent")
    func left() {
        #expect(step(.left, 4) == .collapse(4))
        #expect(step(.left, 5) == .move(to: 4))
        #expect(step(.left, 6) == .move(to: 0))
        #expect(step(.left, 4, collapsed: ["app/Domains/Ai/Providers"]) == .move(to: 0))
        #expect(step(.left, 9) == nil)
        #expect(step(.left, 7, collapsed: ["tests/Unit/Ai"]) == nil)
    }

    @Test("Without a cursor ↑ and End pick the last row, other keys the first; an empty tree does nothing")
    func noCursor() {
        #expect(step(.down, nil) == .move(to: 0))
        #expect(step(.right, nil) == .move(to: 0))
        #expect(step(.up, nil) == .move(to: 9))
        #expect(step(.last, nil) == .move(to: 9))
        #expect(TreeNavigation.step(.down, from: 0, in: []) == nil)
    }

    @Test("Arrows pass over the UNVERSIONED group, which a click does not select either")
    func passOverTheGroup() {
        let untracked = ReviewFile(path: "src/new.py", kind: .untracked, additions: 1, deletions: 0)
        // 0 README.md  1 UNVERSIONED  2 src  3 new.py
        let rows = ReviewTree.groupedRows([file("README.md"), untracked], openUnversioned: [""])
        let open = rows.map { $0.node(collapsed: [], openUnversioned: [""]) }
        #expect(TreeNavigation.step(.down, from: 0, in: open) == .move(to: 2))
        #expect(TreeNavigation.step(.up, from: 2, in: open) == .move(to: 0))
        #expect(TreeNavigation.step(.left, from: 2, in: open) == .collapse(2))
        let closed = rows.prefix(2).map { $0.node(collapsed: [], openUnversioned: []) }
        #expect(TreeNavigation.step(.down, from: 0, in: closed) == nil)
        #expect(TreeNavigation.step(.last, from: nil, in: closed) == .move(to: 0))
    }
}
