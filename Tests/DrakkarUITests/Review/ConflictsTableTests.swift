import AppKit
import DrakkarModel
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Conflicts table")
struct ConflictsTableTests {
    @Test("A file row, which a click selects, shows the hand")
    func rowsShowHand() {
        let table = ConflictsTable()
        table.show(
            [
                ConflictEntry(path: "daemon/conn.py", branch: .modified, incoming: .modified),
                ConflictEntry(path: "README.md", branch: .deleted, incoming: .modified),
            ],
            selected: [],
            names: OperationText.SideNames(branch: "fix-reattach", incoming: "main"),
            actions: ConflictsActions(resolves: [], merge: nil, line: nil)
        )
        let rows = Self.views(in: table).compactMap { $0 as? Surface }.filter { $0.accessibilityRole() == .row }
        #expect(rows.count == 2)
        #expect(rows.filter { !$0.showsPointingHand }.isEmpty)
    }

    private static func views(in view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + views(in: $0) }
    }
}
