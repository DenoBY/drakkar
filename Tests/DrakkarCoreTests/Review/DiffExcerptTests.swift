import DrakkarCore
import Testing

/// The rows of a sample hunk: old 46–47 removed, new 47–49 added in their place.
private let boardRows: [DiffExcerpt.Row] = [
    .init(kind: .removed, text: "        argv = ['ssh', self.host, 'python3', '-', '--helper']", line: 47),
    .init(kind: .removed, text: "        self._proc = subprocess.Popen(argv, stdin=PIPE, stdout=PIPE)", line: 47),
    .init(kind: .added, text: "        argv = ['ssh', self.host, 'drakkar-daemon', '--stdio']", line: 47),
    .init(kind: .added, text: "        self._daemon = DaemonClient.spawn(argv)", line: 48),
    .init(kind: .added, text: "        self._daemon.hello(version=PROTOCOL_VERSION)", line: 49),
]

@Suite("Diff excerpt")
struct DiffExcerptTests {
    @Test("Removed rows count as the new line they were cut before, so old 46–47 + new 47–49 is #L47-49")
    func referenceOfMixedRange() {
        let excerpt = DiffExcerpt(path: "daemon/conn.py", rows: boardRows)
        #expect(excerpt.reference == "@daemon/conn.py#L47-49")
        #expect(excerpt.label == "L47-49")
    }

    @Test("One line is #L48")
    func referenceOfOneLine() {
        let excerpt = DiffExcerpt(path: "daemon/conn.py", rows: [boardRows[3]])
        #expect(excerpt.reference == "@daemon/conn.py#L48")
    }

    @Test("Code is the new file's lines from the first to the last new row, folded lines included")
    func codeFromNewFile() {
        let lines = (1...60).map { "line \($0)" }
        let rows: [DiffExcerpt.Row] = [
            .init(kind: .context, text: "line 10", line: 10),
            .init(kind: .added, text: "line 14", line: 14),
        ]
        let excerpt = DiffExcerpt(path: "a.py", rows: rows)
        #expect(excerpt.code(newFileLines: lines) == (10...14).map { "line \($0)" }.joined(separator: "\n"))
        #expect(excerpt.code(newFileLines: nil) == "line 10\nline 14")
    }

    @Test("Code of a mixed range leaves the removed rows out")
    func codeLeavesRemovedRowsOut() {
        let excerpt = DiffExcerpt(path: "daemon/conn.py", rows: boardRows)
        let expected = boardRows.suffix(3).map(\.text).joined(separator: "\n")
        #expect(excerpt.code(newFileLines: nil) == expected)
    }

    @Test("Removed rows alone copy their own text")
    func codeOfRemovedRows() {
        let excerpt = DiffExcerpt(path: "daemon/conn.py", rows: Array(boardRows.prefix(2)))
        #expect(excerpt.code(newFileLines: ["a"]) == boardRows[0].text + "\n" + boardRows[1].text)
        #expect(excerpt.reference == "@daemon/conn.py#L47")
    }

    @Test("Reference with code: a diff block when the rows have changes")
    func referenceWithDiff() {
        let excerpt = DiffExcerpt(path: "daemon/conn.py", rows: boardRows)
        let expected = """
            @daemon/conn.py#L47-49
            ```diff
            -        argv = ['ssh', self.host, 'python3', '-', '--helper']
            -        self._proc = subprocess.Popen(argv, stdin=PIPE, stdout=PIPE)
            +        argv = ['ssh', self.host, 'drakkar-daemon', '--stdio']
            +        self._daemon = DaemonClient.spawn(argv)
            +        self._daemon.hello(version=PROTOCOL_VERSION)
            ```
            """
        #expect(excerpt.referenceWithCode(showsChanges: true, newFileLines: nil) == expected)
    }

    @Test("Reference with code: a block of the file's language for unchanged rows and in Final")
    func referenceWithCodeBlock() {
        let context = DiffExcerpt(
            path: "daemon/conn.py",
            rows: [.init(kind: .context, text: "    def open(self) -> None:", line: 46)]
        )
        #expect(
            context.referenceWithCode(showsChanges: true, newFileLines: nil)
                == "@daemon/conn.py#L46\n```python\n    def open(self) -> None:\n```"
        )
        let final = DiffExcerpt(path: "daemon/conn.py", rows: Array(boardRows.suffix(3)))
        let text = final.referenceWithCode(showsChanges: false, newFileLines: nil)
        #expect(text.hasPrefix("@daemon/conn.py#L47-49\n```python\n"))
    }

    @Test("A fence grows past backticks in the code; an unknown language is tagged by its extension")
    func fences() {
        let excerpt = DiffExcerpt(path: "notes/README.md", rows: [.init(kind: .context, text: "```swift", line: 1)])
        #expect(excerpt.block(asDiff: false, newFileLines: nil) == "````markdown\n```swift\n````")
        let unknown = DiffExcerpt(path: "conf/app.ini", rows: [.init(kind: .context, text: "a = 1", line: 1)])
        #expect(unknown.block(asDiff: false, newFileLines: nil) == "```ini\na = 1\n```")
    }

    @Test("A fence grows past backticks behind a diff marker or indentation, which could close it too")
    func fencesPastIndentedBackticks() {
        let context = DiffExcerpt(path: "notes/README.md", rows: [.init(kind: .context, text: "```", line: 1)])
        #expect(context.block(asDiff: true, newFileLines: nil) == "````diff\n ```\n````")
        let indented = DiffExcerpt(path: "notes/README.md", rows: [.init(kind: .added, text: "  ```", line: 1)])
        #expect(indented.block(asDiff: false, newFileLines: nil) == "````markdown\n  ```\n````")
    }
}

@Suite("Cut anchors")
struct CutAnchorTests {
    @Test("A replacement's removed lines anchor on its first added line, a removal on the next line")
    func anchors() {
        let hunk = Hunk(
            oldStart: 44,
            oldCount: 7,
            newStart: 44,
            newCount: 6,
            header: "",
            lines: [
                DiffLine(kind: .context, text: "", oldNumber: 45, newNumber: 46),
                DiffLine(kind: .removed, text: "a", oldNumber: 46, newNumber: nil),
                DiffLine(kind: .removed, text: "b", oldNumber: 47, newNumber: nil),
                DiffLine(kind: .added, text: "c", oldNumber: nil, newNumber: 47),
                DiffLine(kind: .added, text: "d", oldNumber: nil, newNumber: 48),
                DiffLine(kind: .context, text: "", oldNumber: 48, newNumber: 49),
                DiffLine(kind: .removed, text: "e", oldNumber: 49, newNumber: nil),
                DiffLine(kind: .context, text: "", oldNumber: 50, newNumber: 50),
            ]
        )
        #expect(hunk.cutAnchors == [46: 47, 47: 47, 49: 50])
    }

    @Test("Lines cut at the start of a file anchor on line 1, at the end past the last line")
    func edges() {
        let start = Hunk(
            oldStart: 1,
            oldCount: 1,
            newStart: 0,
            newCount: 0,
            header: "",
            lines: [DiffLine(kind: .removed, text: "x", oldNumber: 1, newNumber: nil)]
        )
        #expect(start.cutAnchors == [1: 1])
        let end = Hunk(
            oldStart: 9,
            oldCount: 2,
            newStart: 9,
            newCount: 1,
            header: "",
            lines: [
                DiffLine(kind: .context, text: "", oldNumber: 9, newNumber: 9),
                DiffLine(kind: .removed, text: "y", oldNumber: 10, newNumber: nil),
            ]
        )
        #expect(end.cutAnchors == [10: 10])
    }
}
