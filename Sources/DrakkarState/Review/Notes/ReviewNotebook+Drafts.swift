import DrakkarCore
import DrakkarModel
import Foundation

extension ReviewNotebook {
    /// Drafts on the files the Changes panel shows, by path: the target's, or those on the commit it shows.
    package var drafts: [String: NoteDraft.Place] {
        guard let shown = delegate?.notesPlace else { return [:] }
        return shown.commitKey.map { commitDraftPlaces[$0] ?? [:] } ?? draftPlaces[ReviewStore.key(shown.copy)] ?? [:]
    }

    /// The draft on a file of `place`.
    package func draft(inFile path: String, at place: ReviewNotesPlace) -> NoteDraft? {
        if let key = place.commitKey {
            guard let line = commitDraftPlaces[key]?[path], let text = commitDraftTexts[key]?[path] else { return nil }
            return NoteDraft(place: line, text: text)
        }
        let key = ReviewStore.key(place.copy)
        guard let line = draftPlaces[key]?[path], let text = draftTexts[key]?[path] else { return nil }
        return NoteDraft(place: line, text: text)
    }

    /// Keeps the text of an open note editor as the draft of its file.
    ///
    /// An empty editor, or one that still holds the saved note's own text, has nothing to lose and is no draft.
    package func keepDraft(_ draft: NoteDraft, inFile path: String, at place: ReviewNotesPlace) {
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = draft.place.note.flatMap { edited in notes(at: place).first { $0.id == edited.id }?.note.text }
        guard !trimmed.isEmpty, trimmed != saved else {
            discardDraft(inFile: path, at: place)
            return
        }
        if let key = place.commitKey {
            guard commitDraftTexts[key]?[path] != draft.text || commitDraftPlaces[key]?[path] != draft.place else {
                return
            }
            commitDraftTexts[key, default: [:]][path] = draft.text
            if commitDraftPlaces[key]?[path] != draft.place { commitDraftPlaces[key, default: [:]][path] = draft.place }
            return
        }
        let key = ReviewStore.key(place.copy)
        guard draftTexts[key]?[path] != draft.text || draftPlaces[key]?[path] != draft.place else { return }
        draftTexts[key, default: [:]][path] = draft.text
        // Typing changes only the text: the place is set again only when it moves, so Review is not redrawn.
        if draftPlaces[key]?[path] != draft.place { draftPlaces[key, default: [:]][path] = draft.place }
        notesChanged()
    }

    /// Forgets the draft on a file of `place`: it was saved or cancelled.
    package func discardDraft(inFile path: String, at place: ReviewNotesPlace) {
        if let key = place.commitKey {
            commitDraftTexts[key]?[path] = nil
            if commitDraftPlaces[key]?[path] != nil { commitDraftPlaces[key]?[path] = nil }
            return
        }
        let key = ReviewStore.key(place.copy)
        guard draftTexts[key]?[path] != nil || draftPlaces[key]?[path] != nil else { return }
        draftTexts[key]?[path] = nil
        if draftPlaces[key]?[path] != nil { draftPlaces[key]?[path] = nil }
        notesChanged()
    }

    /// Where a draft at `line` in the file at `path` belongs in `document`, the file read again: under the row the
    /// saved note it edits shows under now, then on its code (``DiffDocument/settle(_:notedLines:)``), never on
    /// another saved note's line.
    package func settle(
        _ line: NoteDraft.Place,
        inFile path: String,
        in document: DiffDocument,
        at place: ReviewNotesPlace
    ) -> NoteDraft.Place {
        let noted = Set(notes(inFile: path, at: place).filter { $0.id != line.note?.id }.map(\.rowID))
        return document.settle(following(line, at: place), notedLines: noted)
    }

    /// The saved note a draft at `line` edits, as it is now, when its code changed: its editor keeps the quote.
    package func outdatedNote(of line: NoteDraft.Place, at place: ReviewNotesPlace) -> LineNote? {
        guard let edited = line.note else { return nil }
        let saved = notes(at: place).first { $0.id == edited.id } ?? edited
        return saved.isOutdated ? saved : nil
    }

    /// The line of a draft that edits a saved note, moved under the row the note shows under now: a write
    /// in the file may have moved the note with its code.
    private func following(_ line: NoteDraft.Place, at place: ReviewNotesPlace) -> NoteDraft.Place {
        guard let edited = line.note, let saved = notes(at: place).first(where: { $0.id == edited.id }) else {
            return line
        }
        var line = line
        line.lineID = saved.rowID
        return line
    }

    /// Saves the note written at `line` in the file at `path`: the saved note it edits, or a new note on its
    /// range or its line.
    ///
    /// - Parameters:
    ///   - text: The note.
    ///   - line: Where the editor was.
    ///   - path: The file shown.
    ///   - newFileLines: The file's new lines, for the code of a note on a line whose text `line` lacks.
    ///   - place: The changes the file is one of.
    /// - Returns: True when a new note on a range was written.
    @discardableResult
    package func save(
        _ text: String,
        on line: NoteDraft.Place,
        inFile path: String,
        newFileLines: [String]?,
        at place: ReviewNotesPlace
    ) -> Bool {
        if let existing = line.note {
            if notes(at: place).contains(where: { $0.id == existing.id }) {
                updateNote(existing.id, text: text, at: place)
            } else {
                // Sent or cleared while it was being edited: it comes back as it was, under its row now.
                var restored = existing
                restored.rowLine = line.line
                restored.onRemovedLine = line.onRemovedLine
                if restored.note.endLine == nil {
                    restored.note.line = line.line
                    restored.note.isOnRemovedLine = line.onRemovedLine
                }
                restoreNote(restored, text: text, at: place)
            }
            return false
        }
        if let range = line.range {
            addRangeNote(
                range.excerpt,
                block: range.block,
                rowLine: line.line,
                onRemovedLine: line.onRemovedLine,
                text: text,
                at: place
            )
            return true
        }
        let number = line.line
        let code =
            line.rowText ?? newFileLines.flatMap {
                $0.indices.contains(number - 1) ? $0[number - 1] : nil
            } ?? ""
        addNote(path: path, line: number, onRemovedLine: line.onRemovedLine, code: code, text: text, at: place)
        return false
    }
}
