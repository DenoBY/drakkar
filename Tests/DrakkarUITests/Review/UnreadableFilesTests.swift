import AppKit
import DrakkarCore
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Review of files without text")
struct UnreadableFilesTests {
    private static let size = UnreadableText.size(3_100_000)

    @Test("The diff says why a file has no text, naming it")
    func diffPlaceholder() {
        let cases: [(UnreadableText, String)] = [
            (.tooLarge(bytes: 3_100_000), "dump.sql is too large to show (\(Self.size))"),
            (.notUTF8, "dump.sql is not UTF-8 text"),
            (.binary, "dump.sql is a binary file"),
        ]
        for (unreadable, words) in cases {
            let view = DiffView()
            view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
            let change = FileChange(path: "db/dump.sql", kind: .untracked)
            view.document = DiffDocument(diff: FileDiff(change: change, hunks: [], unreadable: unreadable))
            #expect(view.content.placeholder == words)
        }
    }

    @Test("CHANGED FILES shows the size of a large file, nothing for one not in UTF-8, bin for a binary")
    func treeStats() {
        let files = [
            ReviewFile(
                path: "dump.sql",
                kind: .untracked,
                additions: 0,
                deletions: 0,
                unreadable: .tooLarge(bytes: 3_100_000)
            ),
            ReviewFile(path: "legacy.csv", kind: .untracked, additions: 0, deletions: 0, unreadable: .notUTF8),
            ReviewFile(path: "logo.png", kind: .untracked, additions: 0, deletions: 0, unreadable: .binary),
            ReviewFile(path: "notes.md", kind: .untracked, additions: 12, deletions: 0),
        ]
        let list = ReviewFileList()
        list.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
        list.show(files, tracked: 0, selected: nil, notes: [:], unversionedOpen: true)
        list.layoutSubtreeIfNeeded()
        let words = treeRows(of: list).map { row in
            row.subviews.compactMap { ($0 as? TextLabel)?.stringValue }
        }
        #expect(words.contains(["dump.sql", Self.size]))
        #expect(words.contains(["legacy.csv", ""]))
        #expect(words.contains(["logo.png", "bin"]))
        #expect(words.contains(["notes.md", "+12"]))
    }
}
