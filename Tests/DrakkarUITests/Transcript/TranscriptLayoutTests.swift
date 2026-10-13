import DrakkarCore
import Foundation
import Testing

@testable import DrakkarUI

/// Round numbers so expected heights read easily: 10 pt cells, 20 pt rows, 20 pt gutter.
private func geometry(width: CGFloat = 240) -> TranscriptGeometry {
    TranscriptGeometry(
        width: width,
        charWidth: 10,
        lineHeight: 20,
        gutterWidth: 20,
        paddingTop: 12,
        paddingLeft: 20,
        paddingRight: 20,
        paddingBottom: 24,
        itemGap: 10,
        promptGap: 22,
        cardPadding: CGSize(width: 10, height: 8),
        cardMarginBottom: 8,
        cardMarkerWidth: 20,
        cardTimeWidth: 0
    )
}

@Suite("Transcript wrapping")
struct TranscriptWrapTests {
    @Test("Short text is one row")
    func short() {
        #expect(TranscriptWrap.rows("hello", first: 10, rest: 10) == [0..<5])
    }

    @Test("Text breaks after a space")
    func words() {
        #expect(TranscriptWrap.rows("aaa bbb ccc", first: 8, rest: 8) == [0..<8, 8..<11])
    }

    @Test("A word longer than the row is cut")
    func longWord() {
        #expect(TranscriptWrap.rows("abcdefghij", first: 4, rest: 4) == [0..<4, 4..<8, 8..<10])
    }

    @Test("Continuation rows use the narrower width")
    func hanging() {
        #expect(TranscriptWrap.rows("aa bb cc dd", first: 6, rest: 3) == [0..<6, 6..<9, 9..<11])
    }

    @Test("Wide characters take two columns")
    func wide() {
        #expect(TranscriptWrap.columns(of: "界") == 2)
        #expect(TranscriptWrap.rows("界界界", first: 4, rest: 4) == [0..<2, 2..<3])
    }
}

@Suite("Transcript layout")
struct TranscriptLayoutTests {
    private let builder = TranscriptBlockBuilder()

    @Test("A prompt card wraps its text inside the padding")
    func card() {
        // 240 - 40 padding - 20 card padding - 20 marker = 160 pt = 16 columns.
        let content = builder.content(of: .prompt(text: "one two three four five", date: nil))
        let layout = TranscriptBlockLayout.make(
            content,
            expanded: false,
            isFirst: false,
            afterPrompt: false,
            geometry: geometry()
        )
        #expect(layout.rows.count == 2)
        #expect(layout.card?.lowerBound == 22)
        // Gap, padding, two rows, padding.
        #expect(layout.card?.upperBound == CGFloat(78))
        #expect(layout.height == 78)
    }

    @Test("The first block has no gap; a block after a card merges the card margin with its gap")
    func gaps() {
        let content = builder.content(of: .answer(markdown: "hi"))
        let first = TranscriptBlockLayout.make(
            content,
            expanded: false,
            isFirst: true,
            afterPrompt: false,
            geometry: geometry()
        )
        let afterCard = TranscriptBlockLayout.make(
            content,
            expanded: false,
            isFirst: false,
            afterPrompt: true,
            geometry: geometry()
        )
        let notice = builder.content(of: .notice(text: "x", isError: false))
        let attached = TranscriptBlockLayout.make(
            notice,
            expanded: false,
            isFirst: false,
            afterPrompt: true,
            geometry: geometry()
        )
        #expect(first.height == 20)
        #expect(afterCard.height == 30)
        #expect(attached.height == 28)
    }

    @Test("Folded lines take no rows until the block is unfolded")
    func folding() {
        let output = (1...8).map(String.init).joined(separator: "\n")
        let content = builder.content(
            of: .toolCall(ToolCall(id: "1", name: "Bash", argument: "x", output: output, state: .succeeded))
        )
        let closed = TranscriptBlockLayout.make(
            content,
            expanded: false,
            isFirst: true,
            afterPrompt: false,
            geometry: geometry()
        )
        let open = TranscriptBlockLayout.make(
            content,
            expanded: true,
            isFirst: true,
            afterPrompt: false,
            geometry: geometry()
        )
        #expect(closed.rows.count == 5)
        #expect(open.rows.count == 10)
    }

    @Test("Rows after the first of a list item wrap to the hanging width")
    func hangingRows() {
        let content = builder.content(of: .answer(markdown: "- aaaa bbbb cccc dddd eeee ffff gggg"))
        // Level 1: 240 - 40 - 20 = 180 pt = 18 columns; continuation 16.
        let layout = TranscriptBlockLayout.make(
            content,
            expanded: false,
            isFirst: true,
            afterPrompt: false,
            geometry: geometry()
        )
        #expect(layout.rows.map(\.range) == [0..<17, 17..<32, 32..<36])
    }
}
