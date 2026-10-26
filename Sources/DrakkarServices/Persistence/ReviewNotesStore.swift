import CryptoKit
import DrakkarCore
import Foundation
import Synchronization
import os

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
/// Changes in a row are written once, ``delay`` after the first, each write after the one before. A
/// broken file is moved aside (`<name>.broken.json`) and the project starts without notes; a file from a
/// newer Drakkar, or one that cannot be read, stays as it is and is not written over in this run.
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

    private struct Header: Decodable {
        var version: Int
    }

    private struct Waiting {
        /// Contents not written yet, by project.
        var contents: [String: Content] = [:]
        var timer: Task<Void, Never>?
        var lastWrite: Task<Void, Never>?
        /// Projects whose file this run must not replace: unreadable, or from a newer Drakkar.
        var keptFiles: Set<String> = []
    }

    private let folder: URL
    private let delay: Duration
    private let waiting = Mutex(Waiting())

    /// Creates the store on `folder`, writing changes `delay` after the first of them.
    package init(folder: URL, delay: Duration = .seconds(1)) {
        self.folder = folder
        self.delay = delay
    }

    /// Creates the store in Drakkar's data folder `folder`.
    package convenience init(folder: AppSupportFolder) {
        self.init(folder: folder.url.appending(path: Self.folderName, directoryHint: .isDirectory))
    }

    @concurrent
    package func load(project: String) async -> [String: CopyReviewNotes] {
        if let waiting = waiting.withLock({ $0.contents[project] }) { return waiting.copies }
        await waiting.withLock { $0.lastWrite }?.value
        let file = file(of: project)
        let data: Data
        do {
            guard let read = try JSONFile.read(file) else { return [:] }
            data = read
        } catch {
            Self.log.error("Review notes not read: \(String(describing: error), privacy: .private)")
            keepFile(of: project)
            return [:]
        }
        guard let version = try? JSONDecoder().decode(Header.self, from: data).version else {
            setAside(file, of: project)
            return [:]
        }
        // Reading a newer layout could drop what this version does not know, and the next write would
        // erase it for the newer Drakkar too.
        guard version <= Self.currentVersion else {
            Self.log.error("Review notes come from a newer Drakkar (version \(version)); left as they are")
            keepFile(of: project)
            return [:]
        }
        guard let content = try? JSONDecoder().decode(Content.self, from: data) else {
            setAside(file, of: project)
            return [:]
        }
        return content.copies.filter { !$0.value.isEmpty }
    }

    package func keep(_ copies: [String: CopyReviewNotes], project: String) {
        waiting.withLock { waiting in
            waiting.contents[project] = Content(root: project, copies: copies.filter { !$0.value.isEmpty })
            guard waiting.timer == nil else { return }
            let delay = delay
            // Holds the store until then: what was kept is written even if nothing else holds it.
            waiting.timer = Task { [self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                _ = writeWaiting()
            }
        }
    }

    package func forget(project: String) {
        // An empty project is written as no file at all.
        keep([:], project: project)
    }

    package func flush() async {
        await writeWaiting().value
    }

    /// Starts writing what waits, after the write before it.
    ///
    /// - Returns: The write, done once every file is on disk.
    private func writeWaiting() -> Task<Void, Never> {
        waiting.withLock { waiting in
            waiting.timer?.cancel()
            waiting.timer = nil
            let contents = waiting.contents.filter { !waiting.keptFiles.contains($0.key) }
            waiting.contents = [:]
            let previous = waiting.lastWrite
            let files = contents.map { (file(of: $0.key), $0.value) }
            let write = Task {
                await previous?.value
                for (file, content) in files { Self.write(content, to: file) }
            }
            waiting.lastWrite = write
            return write
        }
    }

    /// Writes a project's file, or removes it once the project has no notes left.
    private static func write(_ content: Content, to file: URL) {
        do {
            if content.copies.isEmpty {
                try FileManager.default.removeItem(at: file)
                return
            }
            try JSONFile.write(JSONFile.encode(content, for: file), to: file, permissions: 0o600)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Nothing was kept for the project.
        } catch {
            log.error("Review notes not written: \(String(describing: error), privacy: .private)")
        }
    }

    private func file(of project: String) -> URL {
        let digest = SHA256.hash(data: Data(project.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(digest).json", directoryHint: .notDirectory)
    }

    private func keepFile(of project: String) {
        waiting.withLock { _ = $0.keptFiles.insert(project) }
    }

    /// Moves a broken file aside, or keeps it in place when it cannot be moved.
    private func setAside(_ file: URL, of project: String) {
        Self.log.error("Review notes file is broken; set aside")
        if JSONFile.setAside(file) == nil { keepFile(of: project) }
    }

    private static let log = Logger(subsystem: "dev.drakkar", category: "review")
}
