import AppKit
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Files tree rows and Find in files matches to VoiceOver")
struct FilesAccessibilityTests {
    private func row(_ id: String, folder: Bool = false, mark: GitMark? = nil) -> FileTreeRow {
        FileTreeRow(
            id: id,
            name: (id as NSString).lastPathComponent,
            depth: 0,
            isFolder: folder,
            isExpanded: false,
            mark: mark
        )
    }

    @Test("A tree row is a button named by its path and mark, a folder's with its slash")
    func treeRowNames() {
        let cell = TreeCell()
        cell.show(row(".env", mark: .ignored), isActive: false, highlight: nil, menuOpen: false)
        #expect(cell.isAccessibilityElement())
        #expect(cell.accessibilityRole() == .button)
        #expect(cell.accessibilityLabel() == ".env · ignored")
        cell.show(row("src/", folder: true), isActive: false, highlight: nil, menuOpen: false)
        #expect(cell.accessibilityLabel() == "src/")
    }

    @Test("Pressing a tree row does what a click does; a note is no button")
    func treeRowPress() {
        let cell = TreeCell()
        cell.show(row("notes.txt"), isActive: false, highlight: nil, menuOpen: false)
        var presses = 0
        cell.onPress = { presses += 1 }
        #expect(cell.accessibilityPerformPress())
        #expect(presses == 1)
        let note = TreeCell()
        note.showNote("Loading…", depth: 1)
        #expect(!note.isAccessibilityElement())
        #expect(!note.accessibilityPerformPress())
    }

    private func hit(_ path: String, line: Int, text: String) -> SearchHit {
        SearchHit(path: path, line: line, text: text, range: NSRange(location: 0, length: 4))
    }

    @Test("Each match is a button named by its file, line and text; the selected one says so")
    func hitNames() throws {
        let list = HitList(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        list.show(
            [
                hit("src/cart.py", line: 1, text: "from x import FEE"),
                hit("src/checkout.py", line: 3, text: "    FEE = 5"),
            ],
            selected: 0,
            query: TextQuery("FEE")
        )
        let rows = try #require(list.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(
            rows.map { $0.accessibilityLabel() } == [
                "src/cart.py:1 · from x import FEE", "src/checkout.py:3 · FEE = 5",
            ]
        )
        #expect(rows.map { $0.accessibilityRole() } == [.button, .button])
        #expect(rows.map { $0.isAccessibilitySelected() } == [true, false])
        #expect(rows.allSatisfy { $0.isAccessibilityEnabled() })
    }

    @Test("The rows stay the same elements while the hits do; another selection moves their selected state")
    func hitIdentity() throws {
        let list = HitList(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        let hits = [hit("a.txt", line: 1, text: "FEE"), hit("b.txt", line: 2, text: "FEE")]
        list.show(hits, selected: 0, query: TextQuery("FEE"))
        let first = try #require(list.accessibilityChildren() as? [NSAccessibilityElement])
        list.show(hits, selected: 1, query: TextQuery("FEE"))
        let again = try #require(list.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(zip(first, again).allSatisfy { $0 === $1 })
        #expect(again.map { $0.isAccessibilitySelected() } == [false, true])
    }

    @Test("A row of an earlier search presses nothing once its match is gone")
    func staleHit() throws {
        let list = HitList(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        list.show(
            [hit("a.txt", line: 1, text: "FEE"), hit("b.txt", line: 2, text: "FEE")],
            selected: 0,
            query: TextQuery("FEE")
        )
        let old = try #require(list.accessibilityChildren() as? [NSAccessibilityElement])
        var picks: [Int] = []
        list.onPick = { index, _ in picks.append(index) }
        list.show([hit("c.txt", line: 7, text: "FEE")], selected: 0, query: TextQuery("FEE"))
        #expect(!old[1].accessibilityPerformPress())
        #expect(picks.isEmpty)
        let rows = try #require(list.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(rows.map { $0.accessibilityLabel() } == ["c.txt:7 · FEE"])
    }

    @Test("Pressing a match selects it as a click does, without opening it")
    func hitPress() throws {
        let list = HitList(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        list.show(
            [hit("a.txt", line: 1, text: "FEE"), hit("b.txt", line: 2, text: "FEE")],
            selected: 0,
            query: TextQuery("FEE")
        )
        var picks: [(Int, Bool)] = []
        list.onPick = { picks.append(($0, $1)) }
        let rows = try #require(list.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(rows[1].accessibilityPerformPress())
        #expect(picks.map(\.0) == [1])
        #expect(picks.map(\.1) == [false])
    }
}
