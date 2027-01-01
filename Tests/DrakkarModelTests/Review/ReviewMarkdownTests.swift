import DrakkarModel
import Foundation
import Testing

@Suite("Review markdown")
struct ReviewMarkdownTests {
    @Test("Notes on a commit name it and say their line numbers are of the files in it")
    func commitTitle() {
        let note = ReviewNote(
            path: "daemon/session.py",
            line: 17,
            code: "tab.write(self.buffer.replay())",
            text: "Open the connection first, replay after."
        )
        let title = ReviewMarkdown.commitTitle(hash: "a41c9e2", subject: "feat(daemon): ring buffer per session")
        let expected = """
            # Review comments on commit a41c9e2 (feat(daemon): ring buffer per session)
            Line numbers are of the files in a41c9e2 (`git show a41c9e2:<path>`); the files may have changed since.
            Answer the questions and change no code for them; change code only where a comment asks for a change.

            ## daemon/session.py
            - **L17** `tab.write(self.buffer.replay())`
              Open the connection first, replay after.

            """
        #expect(ReviewMarkdown.render([note], title: title) == expected)
    }

    @Test("Notes on a branch the folder is not on say where the code is", arguments: ["main", nil])
    func branchTitle(folderBranch: String?) {
        let folder = folderBranch == nil ? "this folder" : "this folder, which is on main"
        #expect(
            ReviewMarkdown.branchTitle("feature/export-csv", folderBranch: folderBranch) == """
                # Review comments on branch feature/export-csv
                The code is in that branch, not in \(folder). Line numbers are of the files in feature/export-csv \
                (`git show feature/export-csv:<path>`).
                """
        )
    }

    @Test("Notes are grouped by file, files and lines sorted, text indented")
    func render() {
        let notes = [
            ReviewNote(path: "Sources/b.swift", line: 7, code: "  return nil  ", text: "Throw instead?"),
            ReviewNote(
                path: "Sources/a.swift",
                line: 42,
                code: "let x = 1",
                text: "Why not a constant?\n\nAlso rename."
            ),
            ReviewNote(path: "Sources/a.swift", line: 3, code: "", text: "Missing import."),
            ReviewNote(path: "README.md", line: 1, code: "# App", text: "Name the app."),
        ]
        let expected = """
            # Review comments
            Answer the questions and change no code for them; change code only where a comment asks for a change.

            ## README.md
            - **L1** `# App`
              Name the app.

            ## Sources/a.swift
            - **L3**
              Missing import.
            - **L42** `let x = 1`
              Why not a constant?

              Also rename.

            ## Sources/b.swift
            - **L7** `return nil`
              Throw instead?

            """
        #expect(ReviewMarkdown.render(notes) == expected)
    }

    @Test("Notes on one line keep the order they were written in")
    func sameLine() {
        let notes = [
            ReviewNote(path: "a.swift", line: 5, code: "x", text: "first"),
            ReviewNote(path: "a.swift", line: 2, code: "y", text: "earlier line"),
            ReviewNote(path: "a.swift", line: 5, code: "x", text: "second"),
        ]
        let lines = ReviewMarkdown.render(notes)?.split(separator: "\n").map(String.init)
        #expect(lines?.filter { $0.hasPrefix("  ") } == ["  earlier line", "  first", "  second"])
    }

    @Test("A custom title replaces the default one")
    func customTitle() {
        let notes = [ReviewNote(path: "a.swift", line: 1, code: "x", text: "t")]
        let head = "# Review of ws-2\n" + ReviewMarkdown.instruction + "\n\n## a.swift"
        #expect(ReviewMarkdown.render(notes, title: "# Review of ws-2")?.hasPrefix(head) == true)
    }

    @Test("Code with backticks gets a longer fence")
    func backticks() {
        let notes = [ReviewNote(path: "a.md", line: 1, code: "use `code` here", text: "t")]
        #expect(ReviewMarkdown.render(notes)?.contains("- **L1** `` use `code` here ``") == true)
    }

    @Test("No notes, no markdown")
    func empty() {
        #expect(ReviewMarkdown.render([ReviewNote]()) == nil)
        #expect(ReviewMarkdown.render([LineNote]()) == nil)
    }
}

@Suite("Range notes in markdown")
struct RangeNoteMarkdownTests {
    @Test("A range note shows its lines and quotes its rows before the text; one-line notes stay as they were")
    func rangeNote() {
        let block = "```diff\n-        self._proc = None\n+        self._daemon = None\n```"
        let notes = [
            ReviewNote(path: "daemon/conn.py", line: 53, code: "return x", text: "Reconnect once."),
            ReviewNote(
                path: "daemon/conn.py",
                line: 47,
                code: "",
                text: "Spawn through the helper.",
                endLine: 49,
                block: block
            ),
        ]
        let expected = """
            # Review comments
            Answer the questions and change no code for them; change code only where a comment asks for a change.

            ## daemon/conn.py
            - **L47-49**
              ```diff
              -        self._proc = None
              +        self._daemon = None
              ```
              Spawn through the helper.
            - **L53** `return x`
              Reconnect once.

            """
        #expect(ReviewMarkdown.render(notes) == expected)
    }

    @Test("A range whose rows stand for one line is labelled with that line")
    func singleLineRange() {
        let note = ReviewNote(path: "a.py", line: 5, code: "", text: "Why?", endLine: 5, block: "```diff\n-x\n```")
        #expect(ReviewMarkdown.render([note])?.contains("- **L5**\n  ```diff") == true)
    }

    @Test("A note on a removed line says its number is in the old file")
    func removedLine() {
        let note = ReviewNote(path: "a.py", line: 4, code: "old()", text: "Why gone?", isOnRemovedLine: true)
        #expect(ReviewMarkdown.render([note])?.contains("- **L4 (removed, old file)** `old()`\n  Why gone?") == true)
    }

    @Test("A note saved before range notes existed still decodes")
    func decodesOldNote() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","path":"a.py","line":3,"code":"x","text":"t"}"#
        let note = try JSONDecoder().decode(ReviewNote.self, from: Data(json.utf8))
        #expect(note.endLine == nil)
        #expect(note.block == nil)
        #expect(!note.isRange)
        #expect(!note.isOnRemovedLine)
    }

    @Test("An outdated note goes by the line it shows under and quotes the code it was written on")
    func outdated() {
        var line = LineNote(
            note: ReviewNote(path: "a.py", line: 53, code: "let x = 1", text: "Why?"),
            onRemovedLine: false,
            rowLine: 54
        )
        line.isOutdated = true
        var blank = LineNote(note: ReviewNote(path: "a.py", line: 9, code: " ", text: "Gap?"), onRemovedLine: false)
        blank.isOutdated = true
        var range = LineNote(
            note: ReviewNote(
                path: "a.py",
                line: 47,
                code: "",
                text: "These",
                endLine: 49,
                block: "```diff\n+a\n```"
            ),
            onRemovedLine: false,
            rowLine: 50
        )
        range.isOutdated = true
        let expected = """
            # Review comments
            Answer the questions and change no code for them; change code only where a comment asks for a change.

            ## a.py
            - **L9 (line changed)**
              Gap?
            - **L50 (lines changed; the note was on L47-49)**
              ```diff
              +a
              ```
              These
            - **L54 (line changed; the note was on)** `let x = 1`
              Why?

            """
        #expect(ReviewMarkdown.render([line, range, blank]) == expected)
    }
}
