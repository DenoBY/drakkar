import DrakkarCore
import Foundation
import Testing

struct TextCleanupTests {
    private func cleaned(
        _ text: String,
        trim: Bool = true,
        newline: Bool = true,
        caret: BufferPosition = BufferPosition(line: 9999, column: 0),
        selection: Int = 0
    ) -> String? {
        TextCleanup(
            of: text,
            trimsTrailingWhitespace: trim,
            endsWithLineBreak: newline,
            caret: caret,
            selectionLength: selection
        )?.text
    }

    @Test("Spaces and tabs at line ends go, and only there")
    func trims() {
        #expect(cleaned("a  \n\tb \t\nc d\n", newline: false) == "a\n\tb\nc d\n")
        #expect(cleaned("  \n", newline: false) == "\n")
    }

    @Test("A text with nothing to clean gives no cleanup")
    func nothing() {
        #expect(cleaned("a\nb\n") == nil)
        #expect(cleaned("") == nil)
        #expect(cleaned("a  \n", trim: false, newline: false) == nil)
    }

    @Test("Without trimming the spaces stay; the last line gets its line break")
    func finalBreak() {
        #expect(cleaned("a  ", trim: false) == "a  \n")
        #expect(cleaned("a", trim: false) == "a\n")
    }

    @Test("A last line of only spaces is removed, not ended; an empty text stays empty")
    func lastLineOfSpaces() {
        #expect(cleaned("a\n   ") == "a\n")
        #expect(cleaned("   ") == "")
    }

    @Test("The line with the caret keeps its spaces")
    func caretLine() {
        let caret = BufferPosition(line: 1, column: 3)
        #expect(cleaned("a  \nb  \nc  \n", caret: caret) == "a\nb  \nc\n")
    }

    @Test("The caret on the last line of spaces keeps them, and the line break still comes")
    func caretOnLastLine() {
        #expect(cleaned("a  \n  ", caret: BufferPosition(line: 1, column: 2)) == "a\n  \n")
    }

    @Test("All the lines of the selection keep their spaces")
    func selection() {
        let text = "a \nb \nc \nd \n"
        #expect(cleaned(text, caret: BufferPosition(line: 1, column: 1), selection: 4) == "a\nb \nc \nd\n")
    }

    @Test("Edits count UTF-16 units past emoji")
    func utf16() throws {
        let cleanup = try #require(
            TextCleanup(
                of: "😀 \nb",
                trimsTrailingWhitespace: true,
                endsWithLineBreak: true,
                caret: BufferPosition(line: 9, column: 0),
                selectionLength: 0
            )
        )
        #expect(cleanup.text == "😀\nb\n")
        #expect(cleanup.edits.map(\.range) == [NSRange(location: 2, length: 1), NSRange(location: 5, length: 0)])
    }

    @Test("Few edits are applied one by one, very many as one that does the same")
    func editsToApply() throws {
        func cleanup(lines: Int) throws -> TextCleanup {
            try #require(
                TextCleanup(
                    of: "keep\n" + String(repeating: "a  \n", count: lines) + "end",
                    trimsTrailingWhitespace: true,
                    endsWithLineBreak: true,
                    caret: BufferPosition(line: 0, column: 0),
                    selectionLength: 0
                )
            )
        }
        let few = try cleanup(lines: 3)
        #expect(few.editsToApply == few.edits)
        let many = try cleanup(lines: 5000)
        #expect(many.text == "keep\n" + String(repeating: "a\n", count: 5000) + "end\n")
        #expect(many.editsToApply.count == 1)
        let joined = try #require(many.editsToApply.first)
        #expect((many.base as NSString).replacingCharacters(in: joined.range, with: joined.text) == many.text)
    }

    @Test("A selection moves with the removals above it and stays before a line break added at it")
    func movedSelection() throws {
        let cleanup = try #require(
            TextCleanup(
                of: "a  \nbc",
                trimsTrailingWhitespace: true,
                endsWithLineBreak: true,
                caret: BufferPosition(line: 1, column: 2),
                selectionLength: 0
            )
        )
        #expect(cleanup.text == "a\nbc\n")
        #expect(cleanup.moved(NSRange(location: 6, length: 0)) == NSRange(location: 4, length: 0))
        #expect(cleanup.moved(NSRange(location: 4, length: 2)) == NSRange(location: 2, length: 2))
        #expect(cleanup.moved(NSRange(location: 2, length: 0)) == NSRange(location: 1, length: 0))
    }
}
