import DrakkarCore
import Foundation

/// A note being written and not saved yet: Review keeps one per copy and file until Save or Cancel, so
/// leaving the file does not lose it.
package struct NoteDraft: Sendable, Hashable {
    /// Where a draft is and what it is on.
    package struct Place: Sendable, Hashable {
        /// The line the editor shows under: in the new file, or in the old one for a removed line.
        package var line: Int
        package var onRemovedLine: Bool
        /// The text of that line, to find it again after the file is read again; `nil` while a saved
        /// note is edited, which stays on its own line.
        package var rowText: String?
        /// The saved note being edited as it was when the edit began, `nil` for a new note; it is saved
        /// again from it when it was sent or cleared meanwhile.
        package var note: LineNote?
        /// The picked rows of a new note on a range.
        package var range: NoteRange?

        package init(
            line: Int,
            onRemovedLine: Bool,
            rowText: String? = nil,
            note: LineNote? = nil,
            range: NoteRange? = nil
        ) {
            self.line = line
            self.onRemovedLine = onRemovedLine
            self.rowText = rowText
            self.note = note
            self.range = range
        }
    }

    package var place: Place
    package var text: String

    package init(place: Place, text: String) {
        self.place = place
        self.text = text
    }
}

/// The picked rows of a new note on a range and the fenced block they go out as.
package struct NoteRange: Sendable, Hashable {
    package var excerpt: DiffExcerpt
    package var block: String

    package init(excerpt: DiffExcerpt, block: String) {
        self.excerpt = excerpt
        self.block = block
    }
}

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
        draftTexts[key, default: [:]][path] = draft.text
        // Typing changes only the text: the place is set again only when it moves, so Review is not redrawn.
        if draftPlaces[key]?[path] != draft.place { draftPlaces[key, default: [:]][path] = draft.place }
    }

    /// Forgets the draft on a file of the target: it was saved or cancelled.
    package func discardDraft(inFile path: String) {
        guard let target else { return }
        let key = Self.key(target)
        draftTexts[key]?[path] = nil
        if draftPlaces[key]?[path] != nil { draftPlaces[key]?[path] = nil }
    }
}
