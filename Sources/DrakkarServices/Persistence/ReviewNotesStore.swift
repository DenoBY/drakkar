import DrakkarModel
import Foundation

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

/// Keeps Review's notes and drafts between launches, one file per project.
package protocol ReviewNotesStore: Sendable {
    /// Reads what is kept for the copies of a project.
    ///
    /// A copy whose folder is not there keeps its notes: its volume may not be mounted yet, and only
    /// deleting the copy in Drakkar drops them.
    ///
    /// - Parameter project: The project's root, normalized (`PathKey.normalized`).
    /// - Returns: Notes by the normalized path of their copy; empty when nothing can be read.
    func load(project: String) async -> [String: CopyReviewNotes]

    /// Keeps `copies` as all the notes of `project`, in place of what was kept before.
    ///
    /// Takes effect at once for ``load(project:)``; the file is written a moment later, off the caller's actor.
    func keep(_ copies: [String: CopyReviewNotes], project: String)

    /// Drops everything kept for `project`, which Drakkar no longer lists.
    func forget(project: String)

    /// Writes what waits to be written and returns once it is on disk.
    func flush() async
}

/// ``ReviewNotesStore`` in Drakkar's data folder: `review-notes/<hash of the project root>.json`, 0600:
/// notes quote code, which may hold keys.
///
/// How it writes and what it does with a broken file: ``ProjectFileStore``.
package final class FileReviewNotesStore: ReviewNotesStore {
    package static let folderName = "review-notes"
    /// Version of the file layout; a file from a newer Drakkar is not read.
    package static let currentVersion = 1

    /// What a project's file holds.
    private struct Content: Codable {
        var version = FileReviewNotesStore.currentVersion
        /// The project's root, for whoever opens the file.
        var root: String
        var copies: [String: CopyReviewNotes]
    }

    private let store: ProjectFileStore<Content>

    /// Creates the store on `folder`, writing changes `delay` after the first of them.
    package init(folder: URL, delay: Duration = .seconds(1)) {
        store = ProjectFileStore(
            folder: folder,
            delay: delay,
            currentVersion: Self.currentVersion,
            isEmpty: \.copies.isEmpty,
            texts: .init(
                category: "review",
                notRead: "Review notes not read",
                notWritten: "Review notes not written",
                broken: "Review notes file is broken; set aside",
                fromNewer: { "Review notes come from a newer Drakkar (version \($0)); left as they are" }
            )
        )
    }

    /// Creates the store in Drakkar's data folder `folder`.
    package convenience init(folder: AppSupportFolder) {
        self.init(folder: folder.url.appending(path: Self.folderName, directoryHint: .isDirectory))
    }

    @concurrent
    package func load(project: String) async -> [String: CopyReviewNotes] {
        await store.load(project: project)?.copies.filter { !$0.value.isEmpty } ?? [:]
    }

    package func keep(_ copies: [String: CopyReviewNotes], project: String) {
        store.keep(Content(root: project, copies: copies.filter { !$0.value.isEmpty }), project: project)
    }

    package func forget(project: String) {
        // An empty project is written as no file at all.
        keep([:], project: project)
    }

    package func flush() async {
        await store.flush()
    }
}
