import DrakkarCore
import Testing

struct TextPositionsTests {
    // "я" is one UTF-16 unit and two UTF-8 bytes; "👋" is two UTF-16 units and four UTF-8 bytes.
    private let line = "я👋x"

    @Test("UTF-16 columns pass through for UTF-16 servers")
    func utf16Identity() {
        #expect(PositionEncoding.utf16.character(ofColumn: 3, in: line) == 3)
        #expect(PositionEncoding.utf16.column(ofCharacter: 3, in: line) == 3)
    }

    @Test("UTF-8 servers count bytes")
    func utf8() {
        #expect(PositionEncoding.utf8.character(ofColumn: 1, in: line) == 2)
        #expect(PositionEncoding.utf8.character(ofColumn: 3, in: line) == 6)
        #expect(PositionEncoding.utf8.column(ofCharacter: 6, in: line) == 3)
    }

    @Test("UTF-32 servers count scalars")
    func utf32() {
        #expect(PositionEncoding.utf32.character(ofColumn: 3, in: line) == 2)
        #expect(PositionEncoding.utf32.column(ofCharacter: 2, in: line) == 3)
    }

    @Test("A position inside a character snaps to its start, past the end to the end")
    func snapping() {
        #expect(PositionEncoding.utf8.column(ofCharacter: 4, in: line) == 1)
        #expect(PositionEncoding.utf16.column(ofCharacter: 99, in: line) == 4)
        #expect(PositionEncoding.utf8.character(ofColumn: 2, in: line) == 2)
    }

    @Test("A server line past the end clamps to the end of the text")
    func bufferPositionClamp() {
        let position = PositionEncoding.utf16.bufferPosition(of: LSPPosition(line: 9, character: 0), in: ["ab", "cde"])
        #expect(position == BufferPosition(line: 1, column: 3))
    }

    @Test("Incremental sync sends only the changed lines")
    func incrementalChange() {
        let change = LineSplice.change(from: "a\nb\nc\n", to: "a\nB\nb2\nc\n", sync: .incremental)
        #expect(
            change.range == LSPRange(start: LSPPosition(line: 1, character: 0), end: LSPPosition(line: 2, character: 0))
        )
        #expect(change.text == "B\nb2\n")
    }

    @Test("Text without a final newline and full-sync servers get the whole text")
    func fullChange() {
        #expect(LineSplice.change(from: "a\nb", to: "a\nc", sync: .incremental).range == nil)
        #expect(
            LineSplice.change(from: "a\n", to: "b\n", sync: .full) == TextDocumentContentChange(range: nil, text: "b\n")
        )
    }

    @Test("Deleting lines sends an empty replacement")
    func deletion() {
        let change = LineSplice.change(from: "a\nb\nc\n", to: "a\nc\n", sync: .incremental)
        #expect(
            change.range == LSPRange(start: LSPPosition(line: 1, character: 0), end: LSPPosition(line: 2, character: 0))
        )
        #expect(change.text.isEmpty)
    }
}
