import DrakkarCore
import DrakkarModel
import Testing

/// The rows of a sample hunk: old 46–47 removed, new 47–49 added in their place.
private let boardRows: [DiffExcerpt.Row] = [
    .init(kind: .removed, text: "        argv = ['ssh', self.host, 'python3', '-', '--helper']", line: 47),
    .init(kind: .removed, text: "        self._proc = subprocess.Popen(argv, stdin=PIPE, stdout=PIPE)", line: 47),
    .init(kind: .added, text: "        argv = ['ssh', self.host, 'drakkar-daemon', '--stdio']", line: 47),
    .init(kind: .added, text: "        self._daemon = DaemonClient.spawn(argv)", line: 48),
    .init(kind: .added, text: "        self._daemon.hello(version=PROTOCOL_VERSION)", line: 49),
]

@Suite("Diff excerpt blocks")
struct DiffExcerptBlockTests {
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
