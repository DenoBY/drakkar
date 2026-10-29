import AppKit
import CoreText
import DrakkarCore
import Testing

@testable import DrakkarUI

private let matches = [10, 40, 70].map { NSRange(location: $0, length: 5) }

@Suite("Find caret")
struct FindCaretTests {
    @Test("The current match is the first one at or after the caret, wrapping to the first")
    func nearestFromCaret() {
        #expect(FindCaret.nearest(in: matches, selection: NSRange(location: 20, length: 0), current: nil) == 1)
        #expect(FindCaret.nearest(in: matches, selection: NSRange(location: 90, length: 0), current: nil) == 0)
        #expect(FindCaret.nearest(in: [], selection: NSRange(location: 0, length: 0), current: nil) == nil)
    }

    @Test("A caret parked at the end of the current match keeps that match on a longer query")
    func caretAtMatchEndKeepsMatch() {
        let caret = FindCaret.caret(after: matches[1])
        #expect(FindCaret.nearest(in: matches, selection: caret, current: matches[1]) == 1)
        #expect(FindCaret.nearest(in: matches, selection: caret, current: nil) == 2)
    }

    @Test("A seeded query starts at its selection and leaves the caret after the match, nothing selected")
    func seededSelectionBecomesCaret() {
        let seeded = NSRange(location: 40, length: 5)
        let current = FindCaret.nearest(in: matches, selection: seeded, current: nil)
        #expect(current == 1)
        let next = FindCaret.selection(seeded, over: matches, current: matches[1])
        #expect(next == NSRange(location: 45, length: 0))
    }

    @Test("Next and previous put the caret at the end of the match")
    func nextPutsCaretAtEnd() {
        #expect(FindCaret.caret(after: matches[2]) == NSRange(location: 75, length: 0))
    }

    @Test("A caret or a selection away from every match is kept")
    func selectionAwayFromMatchesKept() {
        #expect(FindCaret.selection(NSRange(location: 20, length: 0), over: matches, current: matches[1]) == nil)
        #expect(FindCaret.selection(NSRange(location: 20, length: 10), over: matches, current: matches[1]) == nil)
        #expect(FindCaret.selection(NSRange(location: 12, length: 2), over: matches, current: nil) == nil)
    }
}

@MainActor
@Suite("Search hit colours")
struct SearchHitColourTests {
    private func colours(on style: LineHighlight.Style) -> [NSColor] {
        let renderer = DiffLineRenderer(font: FilesFonts.codeSmall, advance: 7)
        let line = renderer.line(
            "def run():",
            color: Theme.Color.textTerminal.nsColor,
            tokens: [SyntaxToken(range: 0..<3, role: .keyword)],
            highlights: [LineHighlight(range: 0..<7, style: style)]
        )
        let runs = CTLineGetGlyphRuns(line.ctLine) as? [CTRun] ?? []
        return runs.compactMap { run in
            (CTRunGetAttributes(run) as NSDictionary)[NSAttributedString.Key.foregroundColor] as? NSColor
        }
    }

    @Test("Text on a search hit keeps its syntax colours, the current hit too")
    func hitKeepsSyntaxColours() {
        let expected = [DesignTokens.Color.syntaxKeyword.nsColor, Theme.Color.textTerminal.nsColor]
        #expect(colours(on: .searchMatch) == expected)
        #expect(colours(on: .currentSearchMatch) == expected)
    }

    @Test("The current hit is the selection colour")
    func currentHitIsSelectionColour() {
        #expect(DesignTokens.Color.searchMatchCurrent == DesignTokens.Color.termSelection)
    }

    @Test("Only the matches that meet the drawn text are drawn, touching ones included")
    func matchesMeetingDrawnText() {
        let meeting = { (location: Int, length: Int) in
            Array(CodeTextView.ranges(matches, meeting: NSRange(location: location, length: length)))
        }
        #expect(meeting(0, 9) == [])
        #expect(meeting(15, 30) == [matches[0], matches[1]])
        #expect(meeting(46, 10) == [])
        #expect(meeting(60, 100) == [matches[2]])
        #expect(meeting(0, 1000) == matches)
        #expect(CodeTextView.ranges([], meeting: NSRange(location: 0, length: 10)).isEmpty)
    }
}
