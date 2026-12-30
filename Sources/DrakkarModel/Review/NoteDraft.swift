#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A note being written and not saved yet: Review keeps one per copy and file until Save or Cancel, so
/// leaving the file, or quitting, does not lose it.
package struct NoteDraft: Sendable, Hashable, Codable {
    /// Where a draft is and what it is on.
    package struct Place: Sendable, Hashable, Codable {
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

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            line = try container.decode(NumberBounds.line, forKey: .line)
            onRemovedLine = try container.decode(Bool.self, forKey: .onRemovedLine)
            rowText = try container.decodeIfPresent(String.self, forKey: .rowText)
            note = try container.decodeIfPresent(LineNote.self, forKey: .note)
            range = try container.decodeIfPresent(NoteRange.self, forKey: .range)
        }

        /// The diff line the editor shows under.
        package var lineID: DiffLineID {
            get { onRemovedLine ? .old(line) : .new(line) }
            set {
                switch newValue {
                case .old(let number): (line, onRemovedLine) = (number, true)
                case .new(let number): (line, onRemovedLine) = (number, false)
                }
            }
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
package struct NoteRange: Sendable, Hashable, Codable {
    package var excerpt: DiffExcerpt
    package var block: String

    package init(excerpt: DiffExcerpt, block: String) {
        self.excerpt = excerpt
        self.block = block
    }
}
