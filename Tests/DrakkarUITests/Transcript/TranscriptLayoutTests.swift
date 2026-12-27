import DrakkarModel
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
        cardTimeWidth: 0,
        stripBarSpace: 12,
        diffGutter: DiffGutter(
            numberColumns: .oldAndNew,
            advance: 10,
            noteInset: 0,
            noteColumn: 0,
            minimumNumberDigits: 2,
            numberPadding: 8,
            signColumn: 20,
            finalNumberPadding: 10,
            finalBarWidth: 3,
            finalBarGap: 15
        ),
        diffFoldHeight: 24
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

    @Test("A long prompt keeps its first rows and its pastes; the label ends the text, folded or open")
    func longPrompt() {
        let text = (1...12).map { "line \($0)" }.joined(separator: "\n")
        let content = builder.content(of: .prompt(text: text, date: nil, pastes: ["a"]))
        let layout = { (expanded: Bool) in
            TranscriptBlockLayout.make(
                content,
                expanded: expanded,
                isFirst: true,
                afterPrompt: false,
                geometry: geometry(width: 400)
            )
        }
        let folded = layout(false).rows
        #expect(folded.count == 8 + 1 + 1)
        #expect(folded[8].kind == .foldLabel(isOpen: false))
        let open = layout(true).rows
        #expect(open.count == 12 + 1 + 2)
        #expect(open[12].kind == .foldLabel(isOpen: true))
        #expect(TranscriptBlockLayout.foldedRows(content, expanded: false, geometry: geometry(width: 400)) == 4)
    }

    @Test("The row of a step is cut before its end until it opens; it joins the row above without a gap")
    func stepRow() {
        let call = ToolCall(
            id: "1",
            name: "Bash",
            argument: "one two three four",
            output: "OK",
            state: .succeeded,
            role: .shell
        )
        let content = builder.content(of: .step(call))
        let layout = { (expanded: Bool) in
            TranscriptBlockLayout.make(
                content,
                expanded: expanded,
                isFirst: false,
                afterPrompt: false,
                joinsPrevious: true,
                geometry: geometry()
            )
        }
        // Level 2: 16 columns, 5 of them for the end and the space before it.
        #expect(layout(false).rows.map(\.range) == [0..<8])
        #expect(layout(false).height == 20)
        #expect(layout(true).rows.prefix(2).map(\.range) == [0..<8, 8..<18])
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
            of: .toolCall(
                ToolCall(id: "1", name: "Ask", argument: "", output: output, state: .succeeded, role: .question)
            )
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

    /// The rows as they read on screen; fold labels as the view writes them.
    private func render(_ content: TranscriptBlockContent, expanded: Bool, width: CGFloat = 240) -> [String] {
        let geometry = geometry(width: width)
        let layout = TranscriptBlockLayout.make(
            content,
            expanded: expanded,
            isFirst: true,
            afterPrompt: false,
            geometry: geometry
        )
        let hidden = TranscriptBlockLayout.foldedRows(content, expanded: expanded, geometry: geometry)
        return layout.rows.map { row in
            if case .foldLabel(let isOpen) = row.kind {
                return TranscriptWords.foldLabel(hidden: hidden, isOpen: isOpen)
            }
            return String(content.lines[row.line].text.slice(utf16: row.range))
        }
    }

    @Test("One long output line folds by the rows it wraps into, and unfolds whole")
    func foldByRows() {
        // Level 2: 240 - 40 - 40 = 160 pt = 16 columns, two five-letter words a row: ten rows.
        let output = (1...20).map { "word\($0 % 10)" }.joined(separator: " ")
        let content = builder.content(
            of: .toolCall(
                ToolCall(id: "1", name: "Ask", argument: "", output: output, state: .succeeded, role: .question)
            )
        )
        #expect(content.lines.count == 2)
        #expect(
            render(content, expanded: false) == [
                "Ask", "word1 word2 ", "word3 word4 ", "word5 word6 ", "… +7 lines",
            ]
        )
        let open = render(content, expanded: true)
        #expect(open.count == 1 + 10 + 1)
        #expect(open[4] == "▾ 7 more lines")
        #expect(open[5] == "word7 word8 ")
        // At 22 columns three words fit a row: seven rows, four of them folded.
        #expect(render(content, expanded: false, width: 300).last == "… +4 lines")
    }

    @Test("Output one row longer than the fold is shown whole")
    func shortOutputNotFolded() {
        let call = ToolCall(
            id: "1",
            name: "Ask",
            argument: "",
            output: "a\nb\nc\nd",
            state: .succeeded,
            role: .question
        )
        let content = builder.content(of: .toolCall(call))
        #expect(render(content, expanded: false) == ["Ask", "a", "b", "c", "d"])
    }

    @Test("A diff's code starts after its numbers and sign; the strip between hunks is Review's height")
    func diffRows() {
        let first = Hunk(
            oldStart: 1,
            oldCount: 1,
            newStart: 1,
            newCount: 1,
            header: "",
            lines: [DiffLine(kind: .added, text: "x", oldNumber: nil, newNumber: 1)]
        )
        let second = Hunk(
            oldStart: 9,
            oldCount: 1,
            newStart: 9,
            newCount: 1,
            header: "",
            lines: [DiffLine(kind: .context, text: String(repeating: "y", count: 30), oldNumber: 9, newNumber: 9)]
        )
        let edit = FileEdit(id: "1", path: "a.txt", hunks: [first, second], additions: 1, deletions: 0)
        let content = builder.content(of: .edit(edit))
        let geometry = geometry()
        let layout = TranscriptBlockLayout.make(
            content,
            expanded: true,
            isFirst: true,
            afterPrompt: false,
            geometry: geometry
        )
        #expect(layout.rows.map(\.line) == [0, 1, 2, 3])
        #expect(layout.rows[2].height == 24)
        #expect(layout.rows[3].y == layout.rows[2].y + 24)
        // Two-digit columns of 20 pt: old to 20, new to 48, the sign from 56, the code from 76.
        let code = content.lines[1]
        #expect(geometry.codeInset(of: code) == 76)
        #expect(geometry.textX(of: code, row: layout.rows[1], inCard: false) == geometry.textX(level: 1) + 76)
        // 76 pt of columns and 30 columns of code are wider than the 180 pt at level 1: the rows scroll together.
        let strip = layout.strips.first
        #expect(strip?.rows == 1..<4)
        #expect(strip?.contentWidth == CGFloat(76 + 300))
        #expect(strip?.fill == nil)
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

@Suite("Transcript tables and code blocks")
struct TranscriptWideLayoutTests {
    private let builder = TranscriptBlockBuilder()

    private func layout(_ markdown: String) -> (TranscriptBlockContent, TranscriptBlockLayout) {
        let content = builder.content(of: .answer(markdown: markdown))
        let layout = TranscriptBlockLayout.make(
            content,
            expanded: false,
            isFirst: true,
            afterPrompt: false,
            geometry: geometry()
        )
        return (content, layout)
    }

    /// The rows as they read on screen, one character per column.
    private func render(_ content: TranscriptBlockContent, _ layout: TranscriptBlockLayout) -> [String] {
        layout.rows.map { row in
            let text = content.lines[row.line].text
            switch row.kind {
            case .text:
                return String(text.slice(utf16: row.range))
            case .tableRule(let rule, let widths):
                return TranscriptTable.rule(rule, widths: widths)
            case .tableCells(let cells, let widths):
                var characters = Array(TranscriptTable.borders(widths: widths))
                for (cell, column) in zip(cells, TranscriptTable.cellColumns(widths: widths)) {
                    let slice = Array(text.slice(utf16: cell))
                    characters.replaceSubrange(column..<(column + slice.count), with: slice)
                }
                return String(characters)
            case .foldLabel(let isOpen):
                return isOpen ? "▾" : "…"
            }
        }
    }

    @Test("A wide table fits the width: the short column keeps its width, the long one wraps by words")
    func wrapsToWidth() {
        // Level 1: 18 columns; borders take 7, so the text gets 11.
        let (content, layout) = layout("| k | long text here that wraps |\n|---|---|\n| a | b |")
        #expect(
            render(content, layout) == [
                "┌───┬────────────┐",
                "│ k │ long text  │",
                "│   │ here that  │",
                "│   │ wraps      │",
                "├───┼────────────┤",
                "│ a │ b          │",
                "└───┴────────────┘",
            ]
        )
        #expect(layout.strips.isEmpty)
        #expect(layout.height == 140)
    }

    @Test("Wrapped Cyrillic rows start at the border, not at a space")
    func cyrillic() {
        let (content, layout) = layout("| к | занимает десятки секунд |\n|---|---|")
        #expect(
            render(content, layout) == [
                "┌───┬────────────┐",
                "│ к │ занимает   │",
                "│   │ десятки    │",
                "│   │ секунд     │",
                "└───┴────────────┘",
            ]
        )
    }

    @Test("A table whose words do not fit scrolls sideways, with a bar under it")
    func overflowingTable() throws {
        let head = "|" + String(repeating: " aaaaaa |", count: 8)
        let rule = "|" + String(repeating: "---|", count: 8)
        let (_, layout) = layout([head, rule, head].joined(separator: "\n"))
        let strip = try #require(layout.strips.first)
        #expect(strip.rows == 0..<5)
        #expect(strip.x == 40)
        #expect(strip.visibleWidth == 180)
        // 8 columns of 6 and 25 columns of borders.
        #expect(strip.contentWidth == 730)
        #expect(strip.maxOffset == 550)
        #expect(strip.barY == 100)
        #expect(layout.height == 112)
    }

    @Test("A code block wider than the view scrolls as one; a narrow one does not")
    func codeBlocks() throws {
        let (_, wide) = layout("```\n" + String(repeating: "x", count: 30) + "\nshort\n```")
        let strip = try #require(wide.strips.first)
        #expect(strip.rows == 0..<2)
        #expect(strip.contentWidth == 320)
        #expect(strip.fill == .code)
        #expect(wide.height == 52)
        let (_, narrow) = layout("```\nshort\n```")
        #expect(narrow.strips.isEmpty)
        #expect(narrow.height == 20)
    }

    @Test("A match in a cell is found in the row that shows it")
    func rowOfCell() throws {
        let (content, layout) = layout("| k | long text here that wraps |\n|---|---|")
        let text = content.lines[0].text
        let offset = try #require(text.range(of: "wraps")).lowerBound.utf16Offset(in: text)
        #expect(layout.rowIndex(line: 0, offset: offset) == 3)
    }
}
