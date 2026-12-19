#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The notes and drafts Review keeps for one working copy.
package struct CopyReviewNotes: Sendable, Hashable, Codable {
    /// Saved notes, in the order they were written.
    package var notes: [LineNote]
    /// Notes being written, by file.
    package var drafts: [String: NoteDraft]

    private enum CodingKeys: String, CodingKey {
        case notes, drafts
    }

    package init(notes: [LineNote] = [], drafts: [String: NoteDraft] = [:]) {
        self.notes = notes
        self.drafts = drafts
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A note or draft this Drakkar cannot read costs only itself.
        notes = try container.decodeEachIfPresent(LineNote.self, forKey: .notes) ?? []
        let drafts = try? container.decodeIfPresent([String: Lossy<NoteDraft>].self, forKey: .drafts)
        self.drafts = (drafts ?? nil)?.compactMapValues(\.value) ?? [:]
    }

    /// True without notes and drafts.
    package var isEmpty: Bool {
        notes.isEmpty && drafts.isEmpty
    }
}

/// Keeps Review's notes and drafts between launches, on the host of their machine.
package protocol ReviewNotesStore: Sendable {
    /// Reads what is kept for the copies of a project, with every change kept before.
    ///
    /// A copy whose folder is not there keeps its notes: its volume may not be mounted yet, and only
    /// deleting the copy in Drakkar drops them.
    ///
    /// - Parameter project: The project's root, normalized.
    /// - Returns: Notes by the normalized path of their copy, empty when none are kept; `nil` when they cannot be
    ///   read.
    func load(project: String) async -> [String: CopyReviewNotes]?

    /// Keeps the change from `previous` to `copies`, note by note and draft by draft, over what other clients
    /// changed.
    ///
    /// Changes in a row go out together a moment later, off the caller's actor, one after the other.
    ///
    /// - Parameters:
    ///   - copies: All the notes of the project after the change.
    ///   - project: The project's root, normalized.
    ///   - previous: The notes before it, as the caller last loaded or kept them.
    func keep(_ copies: [String: CopyReviewNotes], project: String, previous: [String: CopyReviewNotes])

    /// Drops everything kept for `project`, which Drakkar no longer lists, after the changes kept before.
    func forget(project: String)

    /// Sends what waits to be kept and returns once it is.
    func flush() async

    /// The notes of `project` as the host has them under the changes kept that it has not taken yet: what goes to it
    /// later goes from these.
    ///
    /// - Parameter project: The project's root, normalized.
    /// - Returns: `nil` when the host took every change kept.
    func untaken(project: String) -> [String: CopyReviewNotes]?

    /// Returns the projects whose notes another client changed, as the host tells them: `nil` when the host
    /// cannot tell which, as when the subscription starts, so any may have changed.
    func changes() -> AsyncStream<String?>
}

extension ReviewNotesStore {
    /// Every change kept is taken at once.
    package func untaken(project: String) -> [String: CopyReviewNotes]? {
        nil
    }

    /// No other client changes the notes.
    package func changes() -> AsyncStream<String?> {
        AsyncStream { $0.finish() }
    }
}

/// The changes of a project's notes one client made: the host lays them over its own, so other notes and
/// drafts other clients changed stay.
package struct ReviewNotesChanges: Codable, Sendable, Hashable {
    /// The changes by the normalized path of their copy.
    package var copies: [String: CopyChanges]

    /// The changes of one copy.
    package struct CopyChanges: Codable, Sendable, Hashable {
        package var notes: [ListChange<LineNote, UUID>]
        /// Drafts written or changed, by file.
        package var drafts: [String: NoteDraft]
        /// Files whose draft is gone.
        package var removedDrafts: [String]

        /// True when they change nothing of the copy.
        package var isEmpty: Bool {
            notes.isEmpty && drafts.isEmpty && removedDrafts.isEmpty
        }
    }

    /// The changes that turn `old` into `new`.
    package init(from old: [String: CopyReviewNotes], to new: [String: CopyReviewNotes]) {
        var copies: [String: CopyChanges] = [:]
        for key in Set(old.keys).union(new.keys) {
            let before = old[key] ?? CopyReviewNotes()
            let after = new[key] ?? CopyReviewNotes()
            let changes = CopyChanges(
                notes: ListChange.between(before.notes, after.notes, key: \.id),
                drafts: after.drafts.filter { before.drafts[$0.key] != $0.value },
                removedDrafts: before.drafts.keys.filter { after.drafts[$0] == nil }.sorted()
            )
            if !changes.isEmpty { copies[key] = changes }
        }
        self.copies = copies
    }

    /// True when they change nothing.
    package var isEmpty: Bool { copies.isEmpty }

    /// Returns `copies` with the changes laid over them; a copy left without notes and drafts is gone.
    ///
    /// - Parameter copies: The notes as the host keeps them.
    /// - Returns: The new notes.
    package func applied(to copies: [String: CopyReviewNotes]) -> [String: CopyReviewNotes] {
        var copies = copies
        for (key, changes) in self.copies {
            var copy = copies[key] ?? CopyReviewNotes()
            ListChange.apply(changes.notes, to: &copy.notes, key: \.id)
            for path in changes.removedDrafts { copy.drafts[path] = nil }
            copy.drafts.merge(changes.drafts) { _, new in new }
            copies[key] = copy.isEmpty ? nil : copy
        }
        return copies
    }
}
