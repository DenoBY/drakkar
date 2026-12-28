import Testing

@testable import DrakkarUI

@Suite("Transcript markdown")
struct TranscriptMarkdownTests {
    @Test("Inline code, bold and italic become runs without their markers")
    func inlineStyles() {
        let runs = TranscriptMarkdown.inline("Use `attach` **now**, *then* rest", base: .terminal)
        #expect(runs.map(\.text) == ["Use ", "attach", " ", "now", ", ", "then", " rest"])
        #expect(runs[1].mark == .inlineCode)
        #expect(runs[3].isBold && runs[3].ink == .primary)
        #expect(runs[5].isItalic)
    }

    @Test("Snake case names and arithmetic stay plain")
    func namesStayPlain() {
        #expect(TranscriptMarkdown.inline("snake__case__name", base: .terminal).count == 1)
        #expect(TranscriptMarkdown.inline("a * b * c", base: .terminal).count == 1)
    }

    @Test("Paragraph lines are joined; a blank line gives the next block a gap")
    func paragraphs() {
        let lines = TranscriptMarkdown.lines("one **bold\ntext** here\n\nnext", level: 1)
        #expect(lines.map(\.text) == ["one bold text here", "next"])
        #expect(lines[0].gap == .none)
        #expect(lines[1].gap == .item)
    }

    @Test("Headings, bullets, numbers and quotes are recognised")
    func blocks() {
        let lines = TranscriptMarkdown.lines("## Plan\n- first\n  - nested\n12. twelfth\n> quoted\n---", level: 1)
        #expect(lines.map(\.text) == ["Plan", "• first", "  • nested", "12. twelfth", "│ quoted", "───"])
        #expect(lines[0].runs.allSatisfy { $0.isBold })
        #expect(lines[1].hanging == 2)
        #expect(lines[3].hanging == 4)
    }

    @Test("Fenced PHP without its opening tag is coloured as code")
    func fencedPHP() {
        let lines = TranscriptMarkdown.lines("```php\n    return $this->sum;\n```", level: 1)
        #expect(lines[0].runs.contains { $0.text == "return" && $0.ink == .syntax(.keyword) })
    }

    @Test("A fenced block is filled, not wrapped, and coloured by its language")
    func codeBlock() {
        let lines = TranscriptMarkdown.lines("Look:\n```python\ndef attach(self):\n    pass\n```\nDone", level: 1)
        #expect(lines.map(\.text) == ["Look:", "  def attach(self):", "      pass", "Done"])
        #expect(lines[1].fill == .code && !lines[1].wraps)
        #expect(lines[1].runs.contains { $0.text == "def" && $0.ink == .syntax(.keyword) })
        #expect(lines[3].gap == .item)
    }

    @Test("An unclosed fence still shows its code")
    func unclosedFence() {
        let lines = TranscriptMarkdown.lines("```\nlet x = 1", level: 1)
        #expect(lines.map(\.text) == ["  let x = 1"])
    }

    @Test("A table is one line of cells with a bold header, measured for the layout")
    func table() throws {
        let lines = TranscriptMarkdown.lines("| a | bb |\n|---|---|\n| 1 | `two` words |", level: 1)
        #expect(lines.count == 1)
        let table = try #require(lines[0].table)
        #expect(lines[0].text == "a\nbb\n1\ntwo words")
        #expect(table.cells == [[0..<1, 2..<4], [5..<6, 7..<16]])
        #expect(table.natural == [1, 9])
        #expect(table.longestWord == [1, 5])
        #expect(lines[0].runs.filter { $0.text == "bb" }.allSatisfy { $0.isBold && $0.ink == .primary })
        #expect(lines[0].runs.contains { $0.text == "two" && $0.mark == .inlineCode })
    }

    @Test("Short rows of a table get empty cells")
    func raggedTable() throws {
        let lines = TranscriptMarkdown.lines("| a | b | c |\n|---|---|---|\n| 1 |", level: 1)
        let table = try #require(lines.first?.table)
        #expect(table.cells[1].count == 3)
        #expect(table.cells[1][1].isEmpty && table.cells[1][2].isEmpty)
        #expect(table.natural == [1, 1, 1])
    }
}
