import DrakkarModel
import Foundation
import Testing

@testable import DrakkarUI

/// Round numbers so points are easy to aim: 10 pt cells, 20 pt rows, 20 pt gutter.
private func geometry(width: CGFloat = 400) -> TranscriptGeometry {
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

@Suite("Transcript selection")
struct TranscriptSelectionTests {
    private func makeDocument(_ items: [TranscriptItem], width: CGFloat = 400) -> TranscriptDocument {
        let document = TranscriptDocument(builder: TranscriptBlockBuilder())
        document.geometry = geometry(width: width)
        document.update(items)
        return document
    }

    private func selectAll(_ document: TranscriptDocument) -> String {
        document.selection = document.wholeSelection
        return document.selectedText
    }

    private func position(_ block: Int, _ line: Int, _ offset: Int) -> TranscriptPosition {
        TranscriptPosition(block: block, line: line, offset: offset)
    }

    private let longOutput = (1...10).map { "out \($0)" }.joined(separator: "\n")

    @Test("Copying takes prompts and answers without the card marker or gutters, a blank line between blocks")
    func blocks() {
        let document = makeDocument([.prompt(text: "Fix the bug", date: nil), .answer(markdown: "Done.\n\nIt works.")])
        #expect(selectAll(document) == "Fix the bug\n\nDone.\n\nIt works.")
    }

    @Test("Wrapped rows join back into their line")
    func wrapped() {
        // 400 - 40 padding - 20 level = 34 columns.
        let text = "one two three four five six seven eight nine ten eleven twelve"
        let document = makeDocument([.answer(markdown: text)])
        #expect(document.blocks[0].layout.rows.count > 1)
        #expect(selectAll(document) == text)
    }

    @Test("Folded steps copy as the line over them; unfolded, with no blank lines between")
    func folded() {
        let call = ToolCall(id: "1", name: "Bash", argument: "make", output: longOutput, state: .succeeded)
        let document = makeDocument([.toolCall(call)])
        #expect(selectAll(document) == "Used 1 tool")
        document.setExpanded(true, block: 0)
        #expect(document.selectedText == "Used 1 tool\nBash(make)\n" + longOutput)
    }

    @Test("A diff copies its code without line numbers and signs; hunks are a blank line apart")
    func diff() {
        let first = Hunk(
            oldStart: 1,
            oldCount: 1,
            newStart: 1,
            newCount: 1,
            header: "",
            lines: [
                DiffLine(kind: .removed, text: "old()", oldNumber: 1, newNumber: nil),
                DiffLine(kind: .added, text: "new()", oldNumber: nil, newNumber: 1),
            ]
        )
        let second = Hunk(
            oldStart: 9,
            oldCount: 0,
            newStart: 9,
            newCount: 1,
            header: "",
            lines: [DiffLine(kind: .added, text: "end()", oldNumber: nil, newNumber: 9)]
        )
        let edit = FileEdit(id: "1", path: "a.py", hunks: [first, second], additions: 2, deletions: 1)
        let document = makeDocument([.edit(edit)])
        document.setExpanded(true, block: 0)
        #expect(
            selectAll(document) == "a.py +2 \u{2212}1\nold()\nnew()\n\nend()"
        )
    }

    @Test("A press on a diff line's numbers lands at the start of its code")
    func diffNumbers() throws {
        let hunk = Hunk(
            oldStart: 1,
            oldCount: 1,
            newStart: 1,
            newCount: 1,
            header: "",
            lines: [DiffLine(kind: .context, text: "same()", oldNumber: 1, newNumber: 1)]
        )
        let document = makeDocument([.edit(FileEdit(id: "1", path: "a.py", hunks: [hunk], additions: 0, deletions: 0))])
        document.setExpanded(true, block: 0)
        let row = try #require(document.blocks[0].layout.rows.last)
        let geometry = geometry()
        let y = geometry.paddingTop + row.y + geometry.lineHeight / 2
        let onNumber = try #require(document.position(at: CGPoint(x: geometry.textX(level: 1) + 15, y: y)))
        #expect(onNumber == position(0, row.line, 0))
        let inCode = try #require(document.position(at: CGPoint(x: geometry.textX(level: 1) + 76 + 20, y: y)))
        #expect(inCode == position(0, row.line, 2))
    }

    @Test("A table copies its rows one per line, cells between tabs")
    func table() {
        let document = makeDocument([.answer(markdown: "| ab | cd |\n|---|---|\n| ef | gh |")])
        #expect(selectAll(document) == "ab\tcd\nef\tgh")
    }

    @Test("Part of a table copies the cells it reaches")
    func tablePart() throws {
        let document = makeDocument([.answer(markdown: "| ab | cd |\n|---|---|\n| ef | gh |")])
        let table = try #require(document.blocks[0].content.lines[0].table)
        // From the middle of “cd” to the middle of “ef”.
        let start = table.cells[0][1].lowerBound + 1
        let end = table.cells[1][0].lowerBound + 1
        document.selection = TranscriptSelection(anchor: position(0, 0, start), head: position(0, 0, end))
        #expect(document.selectedText == "d\ne")
    }

    @Test("A drag over part of a line selects the characters between the points")
    func drag() throws {
        let document = makeDocument([.answer(markdown: "hello world")])
        let row = try #require(document.blocks[0].layout.rows.first)
        let geometry = geometry()
        let x = geometry.textX(level: 1)
        let y = geometry.paddingTop + row.y + geometry.lineHeight / 2
        // Just past the middle of a cell rounds to the boundary after it.
        let anchor = try #require(document.position(at: CGPoint(x: x + 6 * 10 - 4, y: y)))
        let head = try #require(document.position(at: CGPoint(x: x + 11 * 10 + 30, y: y)))
        #expect(anchor == position(0, 0, 6))
        #expect(head == position(0, 0, 11))
        document.selection = TranscriptSelection(anchor: head, head: anchor)
        #expect(document.selectedText == "world")
    }

    @Test("Above the text is its start, below it the end")
    func edges() throws {
        let document = makeDocument([.prompt(text: "first", date: nil), .answer(markdown: "last")])
        #expect(document.position(at: CGPoint(x: 0, y: -50)) == position(0, 0, 0))
        let end = try #require(document.position(at: CGPoint(x: 0, y: 10_000)))
        #expect(end == position(1, 0, 4))
    }

    @Test("A double click picks a word, a triple click the line after its marker")
    func units() {
        let edit = FileEdit(
            id: "1",
            path: "a.py",
            hunks: [
                Hunk(
                    oldStart: 1,
                    oldCount: 0,
                    newStart: 1,
                    newCount: 1,
                    header: "",
                    lines: [DiffLine(kind: .added, text: "let total = 0", oldNumber: nil, newNumber: 1)]
                )
            ],
            additions: 1,
            deletions: 0
        )
        let document = makeDocument([.edit(edit)])
        let line = document.blocks[0].content.lines[1]
        let word = document.word(at: position(0, 1, 5))
        #expect(word == position(0, 1, 4)...position(0, 1, 9))
        let whole = document.line(at: position(0, 1, 1))
        #expect(whole == position(0, 1, 0)...position(0, 1, line.text.utf16.count))
    }

    @Test("A triple click in a table picks its row")
    func tableRow() throws {
        let document = makeDocument([.answer(markdown: "| ab | cd |\n|---|---|\n| ef | gh |")])
        let table = try #require(document.blocks[0].content.lines[0].table)
        let row = document.line(at: position(0, 0, table.cells[1][1].lowerBound))
        #expect(row == position(0, 0, table.cells[1][0].lowerBound)...position(0, 0, table.cells[1][1].upperBound))
    }

    @Test("The selection keeps its text through a new width")
    func relayout() {
        let text = "one two three four five six seven eight nine ten eleven twelve"
        let document = makeDocument([.answer(markdown: text)])
        document.selection = TranscriptSelection(anchor: position(0, 0, 4), head: position(0, 0, 50))
        let before = document.selectedText
        document.geometry = geometry(width: 200)
        #expect(document.selectedText == before)
    }

    @Test("Items that went away pull the selection back to the text left")
    func clamp() {
        let document = makeDocument([.answer(markdown: "first"), .answer(markdown: "second")])
        document.selection = TranscriptSelection(anchor: position(0, 0, 2), head: position(1, 0, 3))
        document.update([.answer(markdown: "first")])
        #expect(document.selection?.upper == position(0, 0, 5))
        #expect(document.selectedText == "rst")
        document.update([])
        #expect(document.selection == nil)
    }

    @Test("A column lands on the nearest boundary; a wide character counts two")
    func columns() {
        #expect(TranscriptWrap.offset(ofColumn: 0, in: "abc", range: 0..<3) == 0)
        #expect(TranscriptWrap.offset(ofColumn: 2, in: "abc", range: 0..<3) == 2)
        #expect(TranscriptWrap.offset(ofColumn: 9, in: "abc", range: 0..<3) == 3)
        #expect(TranscriptWrap.offset(ofColumn: 1, in: "abc", range: 1..<3) == 2)
        #expect(TranscriptWrap.offset(ofColumn: 2, in: "界界", range: 0..<2) == 1)
        #expect(TranscriptWrap.offset(ofColumn: 3, in: "界界", range: 0..<2) == 2)
    }
}
