import AppKit
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarUI

/// A note on line 53 of `app.py`, written on `code`.
private func lineNote(code: String = "        return self._attached[session_id]", outdated: Bool) -> LineNote {
    var note = LineNote(
        note: ReviewNote(path: "app.py", line: 53, code: code, text: "Reconnect once first."),
        onRemovedLine: false,
        rowLine: 54
    )
    note.isOutdated = outdated
    return note
}

/// A note on new lines 47–49 of `app.py`, outdated.
private func rangeNote() -> LineNote {
    let rows = [
        DiffExcerpt.Row(kind: .added, text: "    argv = ['ssh']", line: 47),
        DiffExcerpt.Row(kind: .added, text: "    spawn(argv)", line: 48),
        DiffExcerpt.Row(kind: .added, text: "    hello()", line: 49),
    ]
    var note = LineNote(
        note: ReviewNote(path: "app.py", line: 47, code: "", text: "Use the helper.", endLine: 49),
        onRemovedLine: false,
        rowLine: 50,
        rows: rows
    )
    note.isOutdated = true
    return note
}

@MainActor
@Suite("Notes on changed lines")
struct OutdatedNoteViewsTests {
    @Test("An outdated note has a ring, `line changed` and the code it was written on with its number then")
    func outdatedLine() throws {
        let note = lineNote(outdated: true)
        let view = SavedNoteView(text: note.note.text, outdated: note, inset: 60)
        let changed = try #require(view.changed)
        #expect(view.mark.mark == .ring)
        #expect(changed.caption.stringValue == "line changed")
        #expect(changed.numbers.map(\.stringValue) == ["53"])
        #expect(changed.code.map(\.stringValue) == ["return self._attached[session_id]"])
        let current = SavedNoteView(text: note.note.text, inset: 60)
        #expect(current.mark.mark == .dot)
        #expect(current.changed == nil)
        #expect(view.height(forWidth: 900) > current.height(forWidth: 900))
    }

    @Test("An outdated range quotes its rows under `lines changed`; a note without code shows only the caption")
    func outdatedRangeAndEmptyCode() throws {
        let range = try #require(SavedNoteView(text: "Use the helper.", outdated: rangeNote(), inset: 60).changed)
        #expect(range.caption.stringValue == "lines changed")
        #expect(range.numbers.map(\.stringValue) == ["47", "48", "49"])
        #expect(range.code.map(\.stringValue) == ["argv = ['ssh']", "spawn(argv)", "hello()"])

        let emptyNote = lineNote(code: "", outdated: true)
        let empty = try #require(SavedNoteView(text: "Also test", outdated: emptyNote, inset: 0).changed)
        #expect(empty.caption.stringValue == "line changed")
        #expect(empty.code.isEmpty)
        #expect(empty.fittingHeight == ReviewMetrics.noteLineHeight)
    }

    @Test("Editing an outdated note keeps its quote above the box")
    func editorKeepsQuote() throws {
        let editor = NoteEditorView(text: "Reconnect once first.", agent: .claude, lines: "line changed", inset: 60)
        let plain = editor.height(forWidth: 900)
        editor.showChanged(lineNote(outdated: true))
        let changed = try #require(editor.changed)
        #expect(changed.code.map(\.stringValue) == ["return self._attached[session_id]"])
        #expect(editor.height(forWidth: 900) > plain)
        editor.showChanged(nil)
        #expect(editor.changed == nil)
        #expect(editor.height(forWidth: 900) == plain)
    }

    @Test("The footer counts the notes on changed lines after the notes, only when there are some")
    func footerLabel() {
        let notes = [lineNote(outdated: true), rangeNote(), lineNote(outdated: false)]
        #expect(
            ReviewNotesLabel.text(notes: notes, drafts: 1).string
                == "● 3 notes in 1 file · 2 on changed lines · 1 draft"
        )
        let label = ReviewNotesLabel.text(notes: [rangeNote()], drafts: 0).string
        #expect(label == "● 1 note in 1 file · 1 on changed line")
        #expect(ReviewNotesLabel.text(notes: [lineNote(outdated: false)], drafts: 0).string == "● 1 note in 1 file")
    }

    @Test("The gutter marks an outdated note's line with a ring, another note's with a dot")
    func gutterMarks() {
        let view = DiffView(options: DiffView.Options(lines: .review))
        view.noteLines = [.new(3), .new(5)]
        view.outdatedNoteLines = [.new(5)]
        #expect(view.content.noteMark(of: .new(3)) == .dot)
        #expect(view.content.noteMark(of: .new(5)) == .ring)
        #expect(view.content.noteMark(of: .new(4)) == nil)
    }
}
