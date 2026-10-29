import DrakkarCore
import Testing

@testable import DrakkarUI

@Suite("Editor line index")
struct LineIndexTests {
    let index = LineIndex("ab\ncde\n\nf")

    @Test("Lines and offsets map both ways; columns past the end clamp to the line")
    func mapping() {
        #expect(index.lineCount == 4)
        #expect(index.line(of: 0) == 0)
        #expect(index.line(of: 3) == 1)
        #expect(index.line(of: 7) == 2)
        #expect(index.line(of: 9) == 3)
        #expect(index.offset(line: 1, column: 2) == 5)
        #expect(index.offset(line: 1, column: .max) == 6)
        #expect(index.offset(line: 9, column: 0) == 8)
        #expect(index.position(of: 5) == BufferPosition(line: 1, column: 2))
    }

    @Test("The widest line counts a tab to the next stop and a surrogate pair as one column")
    func widestColumns() {
        #expect(index.widestColumns == 3)
        #expect(LineIndex("a\tb\n").widestColumns == 5)
        #expect(LineIndex("😀😀\nab").widestColumns == 2)
        #expect(LineIndex("").widestColumns == 0)
    }
}
