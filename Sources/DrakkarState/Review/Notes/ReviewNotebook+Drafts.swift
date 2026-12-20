import DrakkarCore
import DrakkarModel
import Foundation

extension ReviewNotebook {
    /// Drafts on the files shown, by path: the target's, or those on the commit it shows.
    package var drafts: [String: NoteDraft.Place] {
        guard let target else { return [:] }
        guard let commit = delegate?.shownCommit else { return draftPlaces[ReviewStore.key(target)] ?? [:] }
        return commitDraftPlaces[Self.commitKey(target, commit.hash)] ?? [:]
    }

    /// The draft on a file shown.
    package func draft(inFile path: String) -> NoteDraft? {
        guard let target else { return nil }
        if let commit = delegate?.shownCommit {
            let key = Self.commitKey(target, commit.hash)
            guard let place = commitDraftPlaces[key]?[path], let text = commitDraftTexts[key]?[path] else { return nil }
            return NoteDraft(place: place, text: text)
        }
        let key = ReviewStore.key(target)
        guard let place = draftPlaces[key]?[path], let text = draftTexts[key]?[path] else { return nil }
        return NoteDraft(place: place, text: text)
    }

    /// Keeps the text of an open note editor as the draft of its file.
    ///
    /// An empty editor, or one that still holds the saved note's own text, has nothing to lose and is no draft.
    package func keepDraft(_ draft: NoteDraft, inFile path: String) {
        guard let target else { return }
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = draft.place.note.flatMap { edited in notes.first { $0.id == edited.id }?.note.text }
        guard !trimmed.isEmpty, trimmed != saved else {
            discardDraft(inFile: path)
            return
        }
        if let commit = delegate?.shownCommit {
            let key = Self.commitKey(target, commit.hash)
            guard commitDraftTexts[key]?[path] != draft.text || commitDraftPlaces[key]?[path] != draft.place else {
                return
            }
            commitDraftTexts[key, default: [:]][path] = draft.text
            if commitDraftPlaces[key]?[path] != draft.place { commitDraftPlaces[key, default: [:]][path] = draft.place }
            return
        }
        let key = ReviewStore.key(target)
        guard draftTexts[key]?[path] != draft.text || draftPlaces[key]?[path] != draft.place else { return }
        draftTexts[key, default: [:]][path] = draft.text
        // Typing changes only the text: the place is set again only when it moves, so Review is not redrawn.
        if draftPlaces[key]?[path] != draft.place { draftPlaces[key, default: [:]][path] = draft.place }
        notesChanged()
    }

    /// Forgets the draft on a file shown: it was saved or cancelled.
    package func discardDraft(inFile path: String) {
        guard let target else { return }
        if let commit = delegate?.shownCommit {
            let key = Self.commitKey(target, commit.hash)
            commitDraftTexts[key]?[path] = nil
            if commitDraftPlaces[key]?[path] != nil { commitDraftPlaces[key]?[path] = nil }
            return
        }
        let key = ReviewStore.key(target)
        guard draftTexts[key]?[path] != nil || draftPlaces[key]?[path] != nil else { return }
        draftTexts[key]?[path] = nil
        if draftPlaces[key]?[path] != nil { draftPlaces[key]?[path] = nil }
        notesChanged()
    }

    /// Where a draft at `place` in the file at `path` belongs in `document`, the file read again: under the row the
    /// saved note it edits shows under now, then on its code (``DiffDocument/settle(_:notedLines:)``), never on
    /// another saved note's line.
    package func settle(_ place: NoteDraft.Place, inFile path: String, in document: DiffDocument) -> NoteDraft.Place {
        let noted = Set(notes(inFile: path).filter { $0.id != place.note?.id }.map(\.rowID))
        return document.settle(following(place), notedLines: noted)
    }

    /// The saved note a draft at `place` edits, as it is now, when its code changed: its editor keeps the quote.
    package func outdatedNote(of place: NoteDraft.Place) -> LineNote? {
        guard let edited = place.note else { return nil }
        let saved = notes.first { $0.id == edited.id } ?? edited
        return saved.isOutdated ? saved : nil
    }

    /// The place of a draft that edits a saved note, moved under the row the note shows under now: a write
    /// in the file may have moved the note with its code.
    private func following(_ place: NoteDraft.Place) -> NoteDraft.Place {
        guard let edited = place.note, let saved = notes.first(where: { $0.id == edited.id }) else { return place }
        var place = place
        place.lineID = saved.rowID
        return place
    }

    /// Saves the note written at `place` in the file at `path`: the saved note it edits, or a new note on its
    /// range or its line.
    ///
    /// - Parameters:
    ///   - text: The note.
    ///   - place: Where the editor was.
    ///   - path: The file shown.
    ///   - newFileLines: The file's new lines, for the code of a note on a line whose text the place lacks.
    /// - Returns: True when a new note on a range was written.
    @discardableResult
    package func save(_ text: String, at place: NoteDraft.Place, inFile path: String, newFileLines: [String]?) -> Bool {
        if let existing = place.note {
            if notes.contains(where: { $0.id == existing.id }) {
                updateNote(existing.id, text: text)
            } else {
                // Sent or cleared while it was being edited: it comes back as it was, under its row now.
                var restored = existing
                restored.rowLine = place.line
                restored.onRemovedLine = place.onRemovedLine
                if restored.note.endLine == nil {
                    restored.note.line = place.line
                    restored.note.isOnRemovedLine = place.onRemovedLine
                }
                restoreNote(restored, text: text)
            }
            return false
        }
        if let range = place.range {
            addRangeNote(
                range.excerpt,
                block: range.block,
                rowLine: place.line,
                onRemovedLine: place.onRemovedLine,
                text: text
            )
            return true
        }
        let number = place.line
        let code =
            place.rowText ?? newFileLines.flatMap {
                $0.indices.contains(number - 1) ? $0[number - 1] : nil
            } ?? ""
        addNote(path: path, line: number, onRemovedLine: place.onRemovedLine, code: code, text: text)
        return false
    }
}
