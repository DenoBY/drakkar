import DrakkarCore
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

    @Test("A table is drawn with box lines at the width of its columns")
    func table() {
        let lines = TranscriptMarkdown.lines("| a | bb |\n|---|---|\n| 1 | 2 |", level: 1)
        #expect(
            lines.map(\.text) == [
                "┌───┬────┐",
                "│ a │ bb │",
                "├───┼────┤",
                "│ 1 │ 2  │",
                "└───┴────┘",
            ]
        )
        #expect(lines.allSatisfy { !$0.wraps })
    }
}
