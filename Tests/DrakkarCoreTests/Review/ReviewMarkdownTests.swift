import DrakkarCore
import Foundation
import Testing

@Suite("Review markdown")
struct ReviewMarkdownTests {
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
        #expect(
            ReviewMarkdown.render(notes, title: "# Review of ws-2")?.hasPrefix("# Review of ws-2\n\n## a.swift") == true
        )
    }

    @Test("Code with backticks gets a longer fence")
    func backticks() {
        let notes = [ReviewNote(path: "a.md", line: 1, code: "use `code` here", text: "t")]
        #expect(ReviewMarkdown.render(notes)?.contains("- **L1** `` use `code` here ``") == true)
    }

    @Test("No notes, no markdown")
    func empty() {
        #expect(ReviewMarkdown.render([]) == nil)
    }
}
