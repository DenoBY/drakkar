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
}
