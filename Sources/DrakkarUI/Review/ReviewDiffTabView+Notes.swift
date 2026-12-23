import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

extension ReviewDiffTabView {
    func showNotes(_ fileNotes: [LineNote]) {
        var wanted: [DiffLineID: LineNote] = [:]
        for note in fileNotes { wanted[note.rowID] = note }
        diffView.noteLines = Set(wanted.keys).union(editing.map { [$0.line] } ?? [])
        diffView.outdatedNoteLines = Set(wanted.filter(\.value.isOutdated).keys)
        let changed = wanted.filter { notes[$0.key] != $0.value }.map(\.key)
        let removed = notes.keys.filter { wanted[$0] == nil }
        notes = wanted
        for line in removed where editing?.line != line {
            diffView.setAccessory(nil, below: line)
            noteViews[line] = nil
        }
        for line in changed where editing?.line != line {
            guard let note = wanted[line] else { continue }
            let view = SavedNoteView(
                text: note.note.text,
                lines: Self.rangeLabel(note.note),
                outdated: note.isOutdated ? note : nil,
                inset: noteInset,
                right: noteRight
            )
            view.onEdit = { [weak self] in self?.beginEditing(line, note: self?.notes[line], rowText: nil) }
            view.onDelete = { [weak self] in self?.removeNote(note.id) }
            install(view, below: line)
        }
        // A note in lines folded away opens its fold, so no note is out of sight.
        if let document = diffView.document {
            for line in wanted.keys where document.isInGap(line) { diffView.reveal(line) }
        }
    }

    private var notebook: ReviewNotebook { screen.store.notebook }

    private func draft(inFile path: String) -> NoteDraft? {
        changes.flatMap { notebook.draft(inFile: path, at: $0.notesPlace) }
    }

    private func removeNote(_ id: UUID) {
        if let place = changes?.notesPlace { notebook.removeNote(id, at: place) }
    }

    private func install(_ view: NSView, below line: DiffLineID) {
        view.frame.size = NSSize(width: noteWidth, height: height(of: view, width: noteWidth))
        noteViews[line] = view
        diffView.setAccessory(view, below: line)
    }

    private var noteWidth: CGFloat {
        diffView.accessoryWidth
    }

    private func height(of view: NSView, width: CGFloat) -> CGFloat {
        if let saved = view as? SavedNoteView { return saved.height(forWidth: width) }
        if let editor = view as? NoteEditorView { return editor.height(forWidth: width) }
        return view.frame.height
    }

    func resizeNotes() {
        var changed = false
        for view in noteViews.values {
            let height = height(of: view, width: noteWidth)
            if view.frame.height != height {
                view.frame.size.height = height
                changed = true
            }
        }
        if changed { diffView.accessoryLayoutDidChange() }
    }

    /// The code column of the diff, where a note's dot sits.
    private var noteInset: CGFloat {
        guard let selection = shownSelection else { return 0 }
        let numbers = selection.diff.hunks.flatMap(\.lines).flatMap { [$0.oldNumber ?? 0, $0.newNumber ?? 0] }
        let maxNumber = max(numbers.max() ?? 1, selection.newFileLines?.count ?? 0)
        let document = DiffDocument(diff: selection.diff, newFileLines: selection.newFileLines)
        let columns = DiffColumns(
            metrics: diffView.metrics,
            mode: diffView.mode,
            maxNumber: maxNumber,
            hasOldNumbers: document.hasOldNumbers,
            hasNewNumbers: document.hasNewNumbers
        )
        return columns.codeX - (diffView.mode == .final ? ReviewMetrics.finalNoteShift : 0)
    }

    /// Room a note keeps at its right end: its margin past the diff's change map and scroller.
    private var noteRight: CGFloat {
        ReviewMetrics.noteRight + diffView.rightOverlays
    }

    func updateNoteInsets() {
        let inset = noteInset
        let right = noteRight
        for view in noteViews.values {
            (view as? SavedNoteView)?.inset = inset
            (view as? SavedNoteView)?.right = right
            (view as? NoteEditorView)?.inset = inset
            (view as? NoteEditorView)?.right = right
        }
        resizeNotes()
    }

    /// What a note being written is on, as its editor's caption says it: `line 53`, `lines 47–49`.
    static func caption(of place: NoteDraft.Place) -> String {
        let note = place.note?.note
        let lines = place.range?.excerpt.lines ?? note?.endLine.map { (note?.line ?? $0)...$0 }
        return lines.map { $0.count > 1 ? "lines \($0.lowerBound)–\($0.upperBound)" : "line \($0.lowerBound)" }
            ?? "line \(place.line)"
    }

    /// `L47–49` before the text of a range note, `nil` for a one-line note.
    private static func rangeLabel(_ note: ReviewNote) -> String? {
        guard let end = note.endLine else { return nil }
        return end > note.line ? "L\(note.line)–\(end)" : "L\(note.line)"
    }

    func beginEditing(_ line: DiffLineID, note: LineNote?, rowText: String?, range: NoteRange? = nil) {
        // One draft per file: another line takes the keyboard back to it rather than opening a second editor.
        if focusDraft() { return }
        closeEditor()
        guard let path = shownSelection?.file.path else { return }
        var place = NoteDraft.Place(line: 0, onRemovedLine: false, rowText: rowText, note: note, range: range)
        place.lineID = line
        openEditor(Editing(path: path, place: place), text: note?.note.text ?? "", focus: true)
    }

    private func openEditor(_ editing: Editing, text: String, focus: Bool) {
        guard let changes else { return }
        let (store, target) = (screen.store, changes.copy)
        let outdated = store.notebook.outdatedNote(of: editing.place, at: changes.notesPlace)
        var lines = outdated?.changeWording ?? Self.caption(of: editing.place)
        // Written while the server does not answer, the note waits here.
        if let offline = screen.offline { lines += " · kept on this Mac until \(offline.name) is back" }
        let agent = store.agent(of: target)
        let editor = NoteEditorView(
            text: text,
            // swiftlint:disable:next default_agent_fallback - no agent runs in it: the one that would take the note
            agent: target.isMain && agent == nil ? nil : agent?.kind ?? .defaultAgent,
            lines: lines,
            commit: changes.commit.map { NoteCommit(copy: store.name(of: target), hash: GitText.short($0.hash)) },
            inset: noteInset,
            right: noteRight
        )
        editor.showChanged(outdated)
        self.editing = editing
        editor.onCancel = { [weak self] in self?.discardEditor() }
        editor.onSave = { [weak self] text in self?.saveNote(text) }
        editor.onResize = { [weak self] in self?.resizeNotes() }
        editor.onTextChange = { [weak self] in self?.keepDraft() }
        install(editor, below: editing.line)
        diffView.noteLines.insert(editing.line)
        if focus { DispatchQueue.main.async { [weak editor] in editor?.focus() } }
    }

    /// Puts the keyboard back in the open draft; false when the editor is empty or unchanged, so no draft.
    ///
    /// A draft whose line is folded away, or removed while Final is shown, is brought on screen first:
    /// the keyboard must never go into an editor the user cannot see.
    private func focusDraft() -> Bool {
        guard let editing, draft(inFile: editing.path) != nil,
            let editor = noteViews[editing.line] as? NoteEditorView
        else { return false }
        // Still a draft when its line cannot be shown: another note must not take its place.
        guard showLine(editing.line, leavingFinal: true), !editor.isHidden else { return true }
        editor.scrollToVisible(editor.bounds)
        editor.focus()
        return true
    }

    /// Makes a line one of the diff's rows, so the view below it shows.
    ///
    /// - Parameters:
    ///   - line: The line of the note being written.
    ///   - leavingFinal: Switches Final to Changes for a removed line, which Final does not show.
    /// - Returns: False when the line cannot be shown.
    private func showLine(_ line: DiffLineID, leavingFinal: Bool) -> Bool {
        if diffView.reveal(line) { return true }
        guard leavingFinal, diffView.mode == .final else { return false }
        diffView.switchMode(to: .changes)
        return diffView.reveal(line)
    }

    /// Takes the keyboard out of the note editor once its line is not on screen (another mode).
    func keepKeyboardOffHiddenEditor() {
        guard let editing, let editor = noteViews[editing.line], editor.isHidden,
            (window?.firstResponder as? NSView)?.isDescendant(of: editor) == true
        else { return }
        window?.makeFirstResponder(diffView)
    }

    /// Hands the editor's text to the review as the file's draft, so it outlives the editor.
    private func keepDraft() {
        guard let editing, let editor = noteViews[editing.line] as? NoteEditorView else { return }
        guard let place = changes?.notesPlace else { return }
        notebook.keepDraft(NoteDraft(place: editing.place, text: editor.text), inFile: editing.path, at: place)
    }

    /// Opens the draft of a file shown again on its line with its text.
    ///
    /// The draft takes the keyboard, caret at the end, when the file was clicked or the diff had the
    /// keyboard: the user came back to write. Arrows in CHANGED FILES only pass by, so the keyboard
    /// stays in the list.
    func reopenDraft(inFile path: String) {
        let takesKeyboard = screen.clickedFile == path || diffView.hasKeyboard
        screen.clickedFile = nil
        guard let draft = draft(inFile: path), let document = diffView.document, let place = changes?.notesPlace else {
            return
        }
        let editing = Editing(path: path, place: notebook.settle(draft.place, inFile: path, in: document, at: place))
        openEditor(editing, text: draft.text, focus: false)
        // The file comes back with its folds closed and maybe in Final: the editor must show.
        _ = showLine(editing.line, leavingFinal: true)
        keepDraft()
        // After the click is done: the list takes the keyboard once it has reported the file.
        guard takesKeyboard else { return }
        DispatchQueue.main.async { [weak self] in
            // Another file may be shown by then: focus only the draft this reopen chose.
            guard let self, self.editing?.path == path else { return }
            _ = self.focusDraft()
        }
    }

    /// Keeps the note being written on its code after the file was read again
    /// (``ReviewNotebook/settle(_:inFile:in:at:)``).
    func followEditedLine() {
        guard let editing, let document = diffView.document, let place = changes?.notesPlace else { return }
        let settled = Editing(
            path: editing.path,
            place: notebook.settle(editing.place, inFile: editing.path, in: document, at: place)
        )
        if settled.line != editing.line, let editor = noteViews[editing.line] as? NoteEditorView {
            let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: editor) == true
            diffView.setAccessory(nil, below: editing.line)
            noteViews[editing.line] = nil
            // A saved note on the line left comes back on the next render.
            notes[editing.line] = nil
            diffView.noteLines.remove(editing.line)
            install(editor, below: settled.line)
            diffView.noteLines.insert(settled.line)
            if hadKeyboard { editor.focus() }
        }
        if let editor = noteViews[settled.line] as? NoteEditorView {
            // A write may have changed the code of the note being edited, or brought it back.
            let outdated = notebook.outdatedNote(of: settled.place, at: place)
            editor.lines = outdated?.changeWording ?? Self.caption(of: settled.place)
            if (editor.changed == nil) != (outdated == nil) {
                editor.showChanged(outdated)
                resizeNotes()
            }
        }
        self.editing = settled
        // A write may close the fold the line was opened in, or move the note into one; the mode stays
        // as the user left it.
        _ = showLine(settled.line, leavingFinal: false)
        keepKeyboardOffHiddenEditor()
        if settled.place != editing.place { keepDraft() }
    }

    private func saveNote(_ text: String) {
        guard let editing, let selection = shownSelection, let place = changes?.notesPlace else { return }
        notebook.discardDraft(inFile: editing.path, at: place)
        closeEditor()
        let notedRange = notebook.save(
            text,
            on: editing.place,
            inFile: selection.file.path,
            newFileLines: selection.newFileLines,
            at: place
        )
        // The range is noted: the cursor stays on the note's line, the selection goes.
        if notedRange { diffView.placeCursor(on: editing.line) }
    }

    /// Cancel or Esc: the note being written goes, and its draft with it.
    private func discardEditor() {
        guard let editing else { return }
        if let place = changes?.notesPlace { notebook.discardDraft(inFile: editing.path, at: place) }
        closeEditor()
    }

    /// Takes the editor off its line; a draft stays with the review and opens again with its file.
    func closeEditor() {
        guard let editing else { return }
        self.editing = nil
        let line = editing.line
        diffView.setAccessory(nil, below: line)
        noteViews[line] = nil
        // The saved note under it comes back on the next render.
        notes[line] = nil
        diffView.noteLines.remove(line)
        render()
        window?.makeFirstResponder(diffView)
    }
}
