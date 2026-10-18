import AppKit
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("CHANGED FILES rows to VoiceOver")
struct ChangedFileRowAccessibilityTests {
    private func rows(of tree: ChangedFilesTree) -> [NSView] {
        Self.subtree(tree).filter { $0.accessibilityRole() == .button }
    }

    private static func subtree(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree)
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
}
