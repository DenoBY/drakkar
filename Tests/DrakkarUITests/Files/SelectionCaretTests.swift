import AppKit
import Testing

@testable import DrakkarUI

private func range(_ location: Int, _ length: Int) -> NSRange {
    NSRange(location: location, length: length)
}

@Suite("Selection caret")
struct SelectionCaretTests {
    @Test("⇧ and an arrow from a caret: the caret goes with the end that moved")
    func fromCaret() {
        #expect(SelectionCaret.extended(range(6, 1), from: range(6, 0), caret: 6) == 7)
        #expect(SelectionCaret.extended(range(5, 1), from: range(6, 0), caret: 6) == 5)
        #expect(SelectionCaret.extended(range(6, 0), from: range(6, 1), caret: 7) == 6)
    }

    @Test("Extending keeps the anchor, crossing it too")
    func keepsAnchor() {
        // Anchored at 6, the caret at 5: ⌥⇧← moves the start, ⌥⇧→ crosses the anchor.
        #expect(SelectionCaret.extended(range(0, 6), from: range(5, 1), caret: 5) == 0)
        #expect(SelectionCaret.extended(range(6, 5), from: range(0, 6), caret: 0) == 11)
        // Anchored at 6, the caret at 11: ⇧← takes a character back from the end.
        #expect(SelectionCaret.extended(range(6, 4), from: range(6, 5), caret: 11) == 10)
        // A drag back past the anchor.
        #expect(SelectionCaret.extended(range(2, 4), from: range(6, 3), caret: 9) == 2)
    }

    @Test("The same selection keeps its caret")
    func sameSelection() {
        #expect(SelectionCaret.extended(range(6, 5), from: range(6, 5), caret: 6) == 6)
        #expect(SelectionCaret.extended(range(6, 5), from: range(6, 5), caret: 11) == 11)
    }

    @Test("A word dragged back from keeps it: the end that stayed put is the anchor")
    func wordDraggedBack() {
        #expect(SelectionCaret.extended(range(0, 11), from: range(6, 5), caret: 11) == 0)
    }
}

@MainActor
@Suite("Editor selection caret")
struct CodeSelectionCaretTests {
    private func view() -> CodeTextView {
        let view = CodeTextView.make()
        view.string = "hello world foo\nsecond line here\n"
        return view
    }

    @Test("The caret is the terminal's light grey, not the accent")
    func caretColor() {
        #expect(view().insertionPointColor == Theme.Color.textBody.nsColor)
    }

    @Test("A selection made in one step has the caret at its end")
    func oneStep() {
        let view = view()
        view.setSelectedRange(range(16, 0))
        view.setSelectedRange(range(6, 5))
        #expect(view.selectionCaretOffset == 11)
        view.selectAll(nil)
        #expect(view.selectionCaretOffset == 33)
    }

    @Test("⇧ and the arrows move the caret with the end they move")
    func shiftArrows() {
        let view = view()
        view.setSelectedRange(range(6, 0))
        view.doCommand(by: #selector(NSResponder.moveLeftAndModifySelection(_:)))
        view.doCommand(by: #selector(NSResponder.moveLeftAndModifySelection(_:)))
        #expect(view.selectedRange() == range(4, 2))
        #expect(view.selectionCaretOffset == 4)
        // ⌥⇧→ takes the caret to the end of `hello`, the anchor staying at 6.
        view.doCommand(by: #selector(NSResponder.moveWordRightAndModifySelection(_:)))
        #expect(view.selectedRange() == range(5, 1))
        #expect(view.selectionCaretOffset == 5)
        view.doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))
        view.doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))
        #expect(view.selectedRange() == range(6, 1))
        #expect(view.selectionCaretOffset == 7)
    }
}

@Suite("Esc with a selection")
struct SelectionEscapeTests {
    @Test("The caret stays at the active end")
    func activeEnd() {
        #expect(SelectionCaret.collapsed(range(4, 3), caret: 7) == 7)
        #expect(SelectionCaret.collapsed(range(4, 3), caret: 4) == 4)
    }

    @Test("A stale caret is clamped into the selection; no selection means nothing to do")
    func clampedAndEmpty() {
        #expect(SelectionCaret.collapsed(range(4, 3), caret: 99) == 7)
        #expect(SelectionCaret.collapsed(range(4, 0), caret: 4) == nil)
    }

    @Test("The caret line follows the active end, also over several lines")
    func caretLineOffset() {
        #expect(SelectionCaret.offset(in: range(4, 0), caret: 4) == 4)
        #expect(SelectionCaret.offset(in: range(4, 30), caret: 34) == 34)
        #expect(SelectionCaret.offset(in: range(4, 30), caret: 4) == 4)
    }
}
