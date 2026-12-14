import DrakkarModel
import Testing

struct GrepParserTests {
    @Test("Path, line and text of every record; the column is dropped")
    func records() {
        let output =
            "daemon/conn.py\u{0}57\u{0}18\u{0}            self.reconnect()\n"
            + "docs/plan md/заметка.md\u{0}42\u{0}3\u{0}- Reconnect: the daemon survives\n"
        #expect(
            GitParser.grep(output) == [
                GrepLine(path: "daemon/conn.py", line: 57, text: "            self.reconnect()"),
                GrepLine(path: "docs/plan md/заметка.md", line: 42, text: "- Reconnect: the daemon survives"),
            ]
        )
    }

    @Test("A CRLF line loses its carriage return; a NUL in the text stays text")
    func crlfAndNul() {
        let output = "a.txt\u{0}1\u{0}1\u{0}one\r\nb.txt\u{0}2\u{0}1\u{0}x\u{0}y\n"
        #expect(
            GitParser.grep(output) == [
                GrepLine(path: "a.txt", line: 1, text: "one"),
                GrepLine(path: "b.txt", line: 2, text: "x\u{0}y"),
            ]
        )
    }

    @Test("A path with a line feed stays one path")
    func pathWithLineFeed() {
        let output = "odd\nname.txt\u{0}3\u{0}1\u{0}found\nb.txt\u{0}2\u{0}1\u{0}x\n"
        #expect(
            GitParser.grep(output) == [
                GrepLine(path: "odd\nname.txt", line: 3, text: "found"),
                GrepLine(path: "b.txt", line: 2, text: "x"),
            ]
        )
    }

    @Test("Records of another shape are skipped")
    func garbage() {
        #expect(GitParser.grep("warning: something\n\nx\u{0}nan\u{0}1\u{0}t\n").isEmpty)
    }

    @Test("ls-files -z paths")
    func paths() {
        #expect(GitParser.paths("a.py\u{0}dir/b c.swift\u{0}") == ["a.py", "dir/b c.swift"])
        #expect(GitParser.paths("").isEmpty)
    }
}
