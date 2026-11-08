import DrakkarCore
import DrakkarModel
import Foundation

extension ReviewStore {
    /// Drafts on the target's files, by path.
    package var drafts: [String: NoteDraft.Place] {
        target.flatMap { draftPlaces[Self.key($0)] } ?? [:]
    }

    /// The draft on a file of the target.
    package func draft(inFile path: String) -> NoteDraft? {
        guard let target else { return nil }
        let key = Self.key(target)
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
        let key = Self.key(target)
        guard draftTexts[key]?[path] != draft.text || draftPlaces[key]?[path] != draft.place else { return }
        draftTexts[key, default: [:]][path] = draft.text
        // Typing changes only the text: the place is set again only when it moves, so Review is not redrawn.
        if draftPlaces[key]?[path] != draft.place { draftPlaces[key, default: [:]][path] = draft.place }
        notesChanged()
    }

    /// Forgets the draft on a file of the target: it was saved or cancelled.
    package func discardDraft(inFile path: String) {
        guard let target else { return }
        let key = Self.key(target)
        guard draftTexts[key]?[path] != nil || draftPlaces[key]?[path] != nil else { return }
        draftTexts[key]?[path] = nil
        if draftPlaces[key]?[path] != nil { draftPlaces[key]?[path] = nil }
        notesChanged()
    }
}
