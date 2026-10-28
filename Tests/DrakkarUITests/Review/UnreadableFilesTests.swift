import AppKit
import DrakkarCore
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Review of files without text")
struct UnreadableFilesTests {
    @Test("Review's diff says why a file has no text, naming it")
    func diffPlaceholder() {
        let cases: [(UnreadableText, String)] = [
            (.tooLarge(bytes: 3_100_000), "dump.sql is too large to show (3.1 MB)"),
            (.notUTF8, "dump.sql is not UTF-8 text"),
            (.binary, "dump.sql is a binary file"),
        ]
        for (unreadable, words) in cases {
            let options = DiffView.Options(lines: .review, namesUnreadable: true)
            #expect(placeholder(of: unreadable, options: options) == words)
        }
    }

    @Test("Outside Review (the Commit window, the Git log) a file without text reads Binary file")
    func diffPlaceholderOutsideReview() {
        for unreadable in [UnreadableText.tooLarge(bytes: 3_100_000), .notUTF8, .binary] {
            #expect(placeholder(of: unreadable, options: DiffView.Options(lines: .copy)) == "Binary file")
            #expect(placeholder(of: unreadable, options: DiffView.Options(numberColumns: .newOnly)) == "Binary file")
        }
    }

    private func placeholder(of unreadable: UnreadableText, options: DiffView.Options) -> String {
        let view = DiffView(options: options)
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
        let change = FileChange(path: "db/dump.sql", kind: .untracked)
        view.document = DiffDocument(diff: FileDiff(change: change, hunks: [], unreadable: unreadable))
        return view.content.placeholder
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
        list.show(files, tracked: 0, selected: nil, notes: [:], openUnversioned: [""])
        list.layoutSubtreeIfNeeded()
        let words = treeRows(of: list).map { row in
            row.subviews.compactMap { ($0 as? TextLabel)?.stringValue }
        }
        #expect(words.contains(["dump.sql", "3.1 MB"]))
        #expect(words.contains(["legacy.csv", ""]))
        #expect(words.contains(["logo.png", "bin"]))
        #expect(words.contains(["notes.md", "+12"]))
    }
}
