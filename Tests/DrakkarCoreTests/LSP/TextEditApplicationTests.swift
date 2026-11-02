import DrakkarCore
import Testing

struct TextEditApplicationTests {
    private func edit(_ start: (Int, Int), _ end: (Int, Int), _ text: String) -> LSPTextEdit {
        LSPTextEdit(
            range: LSPRange(
                start: LSPPosition(line: start.0, character: start.1),
                end: LSPPosition(line: end.0, character: end.1)
            ),
            newText: text
        )
    }

    private func apply(
        _ edits: [LSPTextEdit],
        to text: String,
        encoding: PositionEncoding = .utf16
    ) throws(TextEditFailure) -> String {
        try TextEditApplication.apply(edits, to: text, encoding: encoding)
    }

    @Test("Edits go in by the offsets of the text as it was, whatever their order")
    func severalEdits() throws {
        let text = "aaa\nbbb\nccc\n"
        let edits = [edit((2, 0), (2, 1), "CC"), edit((0, 1), (0, 2), ""), edit((1, 0), (2, 0), "x\ny\n")]
        #expect(try apply(edits, to: text) == "aa\nx\ny\nCCcc\n")
        #expect(try apply(edits.reversed(), to: text) == "aa\nx\ny\nCCcc\n")
    }

    @Test("No edits leave the text as it is")
    func noEdits() throws {
        #expect(try apply([], to: "a\n") == "a\n")
    }

    @Test("Inserts at one place keep the order of the array; a replace may follow them there")
    func insertsAtOnePlace() throws {
        #expect(try apply([edit((0, 1), (0, 1), "x"), edit((0, 1), (0, 1), "y")], to: "ab") == "axyb")
        #expect(try apply([edit((0, 1), (0, 1), "x"), edit((0, 1), (0, 2), "y")], to: "ab") == "axy")
    }

    @Test("Edits that touch but do not overlap are fine")
    func touching() throws {
        #expect(try apply([edit((0, 0), (0, 1), "x"), edit((0, 1), (0, 2), "y")], to: "ab") == "xy")
    }

    @Test("Overlapping edits are refused, the replace before an insert at its start too")
    func overlapping() {
        #expect(throws: TextEditFailure.overlapping) {
            try apply([edit((0, 0), (0, 2), "x"), edit((0, 1), (0, 3), "y")], to: "abcd")
        }
        #expect(throws: TextEditFailure.overlapping) {
            try apply([edit((0, 1), (0, 2), "x"), edit((0, 1), (0, 1), "y")], to: "abcd")
        }
        #expect(throws: TextEditFailure.overlapping) {
            try apply([edit((0, 1), (0, 2), "x"), edit((0, 1), (0, 2), "y")], to: "abcd")
        }
    }

    @Test("A character past its line stands for the end of the line, in every encoding")
    func pastTheLine() throws {
        #expect(try apply([edit((0, 0), (0, 3), "x")], to: "ab\ncd\n") == "x\ncd\n")
        #expect(try apply([edit((0, 99), (0, 99), "x")], to: "ab\ncd\n") == "abx\ncd\n")
        #expect(try apply([edit((2, 0), (2, 5), "x")], to: "ab\ncd\n") == "ab\ncd\nx")
        #expect(try apply([edit((0, 99), (0, 99), "Y")], to: "я👋", encoding: .utf8) == "я👋Y")
        #expect(try apply([edit((0, 99), (0, 99), "Y")], to: "я👋", encoding: .utf32) == "я👋Y")
    }

    @Test("A line past the text is refused, not clamped")
    func outOfBounds() {
        #expect(throws: TextEditFailure.outOfBounds(LSPPosition(line: 4, character: 0))) {
            try apply([edit((4, 0), (4, 0), "x")], to: "ab\ncd\n")
        }
        #expect(throws: TextEditFailure.outOfBounds(LSPPosition(line: 3, character: 1))) {
            try apply([edit((3, 1), (3, 1), "x")], to: "ab\ncd\n")
        }
        #expect(throws: TextEditFailure.outOfBounds(LSPPosition(line: -1, character: 0))) {
            try apply([edit((-1, 0), (0, 0), "x")], to: "ab")
        }
        #expect(throws: TextEditFailure.outOfBounds(LSPPosition(line: 0, character: -1))) {
            try apply([edit((0, -1), (0, 0), "x")], to: "ab")
        }
    }

    @Test("A range that ends before it starts is refused")
    func backwards() {
        #expect(throws: TextEditFailure.outOfBounds(LSPPosition(line: 0, character: 1))) {
            try apply([edit((0, 2), (0, 1), "x")], to: "abc")
        }
    }

    @Test("The end of the text can be named by the line after the last, at column zero")
    func endOfText() throws {
        #expect(try apply([edit((1, 0), (1, 0), "x")], to: "ab") == "abx")
        #expect(try apply([edit((0, 0), (1, 0), "x")], to: "ab") == "x")
        #expect(try apply([edit((1, 0), (1, 0), "x")], to: "ab\n") == "ab\nx")
        #expect(try apply([edit((2, 0), (2, 0), "x")], to: "ab\n") == "ab\nx")
        #expect(try apply([edit((0, 2), (0, 2), "x")], to: "ab") == "abx")
        #expect(try apply([edit((0, 0), (0, 0), "x")], to: "") == "x")
        #expect(try apply([edit((1, 0), (1, 0), "x")], to: "") == "x")
    }

    @Test("Characters are counted in the server's encoding")
    func encodings() throws {
        // "я" is one UTF-16 unit and two UTF-8 bytes; "👋" is two UTF-16 units and four UTF-8 bytes.
        let text = "я👋x"
        #expect(try apply([edit((0, 3), (0, 4), "Y")], to: text, encoding: .utf16) == "я👋Y")
        #expect(try apply([edit((0, 6), (0, 7), "Y")], to: text, encoding: .utf8) == "я👋Y")
        #expect(try apply([edit((0, 2), (0, 3), "Y")], to: text, encoding: .utf32) == "я👋Y")
    }

    @Test("A position inside a character is refused in every encoding")
    func insideCharacter() {
        let text = "я👋x"
        #expect(throws: TextEditFailure.outOfBounds(LSPPosition(line: 0, character: 2))) {
            try apply([edit((0, 2), (0, 2), "x")], to: text, encoding: .utf16)
        }
        #expect(throws: TextEditFailure.outOfBounds(LSPPosition(line: 0, character: 1))) {
            try apply([edit((0, 1), (0, 1), "x")], to: text, encoding: .utf8)
        }
    }

    @Test("Lines end with \\n, \\r\\n or \\r; the ending is not part of the line")
    func lineEndings() throws {
        #expect(try apply([edit((1, 0), (1, 1), "X")], to: "a\r\nb\r\n") == "a\r\nX\r\n")
        #expect(try apply([edit((1, 0), (1, 1), "X")], to: "a\rb\n") == "a\rX\n")
        #expect(try apply([edit((2, 0), (2, 1), "X")], to: "a\r\rc") == "a\r\rX")
        #expect(try apply([edit((0, 2), (0, 2), "X")], to: "a\r\nb") == "aX\r\nb")
    }

    @Test("Text around an edit stays byte for byte: decomposed letters are not composed")
    func preservesBytes() throws {
        let text = "e\u{301}\nb"
        let result = try apply([edit((1, 0), (1, 1), "c")], to: text)
        #expect(Array(result.utf8) == Array("e\u{301}\nc".utf8))
    }

    @Test("A refused edit among good ones refuses all of them")
    func allOrNothing() {
        #expect(throws: TextEditFailure.outOfBounds(LSPPosition(line: 9, character: 0))) {
            try apply([edit((0, 0), (0, 1), "x"), edit((9, 0), (9, 0), "y")], to: "ab")
        }
    }
}
