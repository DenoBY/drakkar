import AppKit
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("CHANGED FILES rows to VoiceOver")
struct ChangedFileRowAccessibilityTests {
    private func rows(of tree: ChangedFilesTree) -> [NSAccessibilityElement] {
        (tree.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
            .filter { $0.accessibilityRole() == .button }
    }

    private func tree(_ files: [ReviewFile]) -> ChangedFilesTree {
        let tree = ChangedFilesTree(frame: NSRect(x: 0, y: 0, width: 280, height: 400))
        tree.show(files, selected: nil)
        return tree
    }

    @Test("A file row is a button named by its path and change")
    func roleAndLabel() throws {
        let tree = tree([ReviewFile(path: "daemon/conn.py", kind: .modified, additions: 3, deletions: 1)])
        // The folder `daemon` is a button too; the file's row comes under it.
        let labels = rows(of: tree).compactMap { $0.accessibilityLabel() }
        #expect(labels.contains("daemon/conn.py · modified"))
        let row = try #require(rows(of: tree).first { $0.accessibilityLabel() == "daemon/conn.py · modified" })
        #expect(row.isAccessibilityElement())
    }

    @Test("Pressing a file row selects that file, as a click does")
    func press() throws {
        let tree = tree([
            ReviewFile(path: "notes.txt", kind: .modified, additions: 2, deletions: 2),
            ReviewFile(path: "todo.txt", kind: .modified, additions: 1, deletions: 0),
        ])
        var selected: [String] = []
        tree.onSelect = { selected.append($0) }
        let todo = try #require(rows(of: tree).first { $0.accessibilityLabel() == "todo.txt · modified" })
        #expect(todo.accessibilityPerformPress())
        #expect(selected == ["todo.txt"])
    }

    @Test("The tree is a list named for VoiceOver, its rows in the order they are drawn")
    func list() {
        let tree = tree([ReviewFile(path: "daemon/conn.py", kind: .modified, additions: 3, deletions: 1)])
        #expect(tree.accessibilityRole() == .list)
        #expect(tree.accessibilityLabel() == "Changed files")
        #expect(rows(of: tree).compactMap { $0.accessibilityLabel() } == ["daemon", "daemon/conn.py · modified"])
    }

    @Test("A file row reads its counts after its name; a folder row whether it is open and how many files it has")
    func values() throws {
        let tree = tree([
            ReviewFile(path: "daemon/conn.py", kind: .modified, additions: 3, deletions: 1),
            ReviewFile(path: "daemon/session.py", kind: .added, additions: 2, deletions: 0),
        ])
        let rows = rows(of: tree)
        let folder = try #require(rows.first { $0.accessibilityLabel() == "daemon" })
        #expect(folder.accessibilityValue() as? String == "open, 2 files")
        let file = try #require(rows.first { $0.accessibilityLabel() == "daemon/conn.py · modified" })
        #expect(file.accessibilityValue() as? String == "+3 −1")
    }

    @Test("Collapse and Expand fold a folder, as a click on its chevron does")
    func foldActions() throws {
        let tree = tree([ReviewFile(path: "daemon/conn.py", kind: .modified, additions: 3, deletions: 1)])
        let folder = try #require(rows(of: tree).first { $0.accessibilityLabel() == "daemon" })
        let collapse = try #require(folder.accessibilityCustomActions()?.first)
        #expect(collapse.name == "Collapse")
        #expect(collapse.handler?() == true)
        #expect(rows(of: tree).compactMap { $0.accessibilityLabel() } == ["daemon"])
        let closed = try #require(rows(of: tree).first)
        #expect(closed.accessibilityValue() as? String == "closed, 1 file")
        let expand = try #require(closed.accessibilityCustomActions()?.first)
        #expect(expand.name == "Expand")
        #expect(expand.handler?() == true)
        #expect(rows(of: tree).count == 2)
    }
}
